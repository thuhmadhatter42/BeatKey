import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics

enum PermissionKind: String, CaseIterable {
    case screen
    case microphone
    case accessibility

    var title: String {
        switch self {
        case .screen:
            if #available(macOS 15.0, *) { return "Screen & System Audio Recording" }
            return "Screen Recording"
        case .microphone: return "Microphone"
        case .accessibility: return "Accessibility"
        }
    }

    var feature: String {
        switch self {
        case .screen: return "Listen to Mac audio"
        case .microphone: return "Listen to an input"
        case .accessibility: return "Send to your DAW"
        }
    }

    var why: String {
        switch self {
        case .screen: return "macOS keeps Mac audio under this setting. Beat Key only uses the sound and saves nothing."
        case .microphone: return "So Beat Key can hear the mic or interface you picked. Nothing is recorded or saved."
        case .accessibility: return "So Beat Key can type the tempo and key into your DAW for you."
        }
    }

    var instruction: String { "In System Settings, turn on Beat Key." }

    var addByHand: String? {
        self == .microphone ? nil : "Not in the list? Click +, then choose Beat Key in Applications."
    }

    var granted: String { "Done. \(feature) works now." }

    var settingsAnchor: String {
        switch self {
        case .screen: return "Privacy_ScreenCapture"
        case .microphone: return "Privacy_Microphone"
        case .accessibility: return "Privacy_Accessibility"
        }
    }

    var legacyURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.preference.security?\(settingsAnchor)")!
    }

    var modernURL: URL {
        URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?\(settingsAnchor)")!
    }

    var settingsURLs: [URL] {
        if #available(macOS 13.0, *) { return [modernURL, legacyURL] }
        return [legacyURL]
    }
}

enum PermissionState: Equatable {
    case granted
    case notDetermined
    case denied
}

protocol PermissionChecking: AnyObject {
    func state(_ kind: PermissionKind) -> PermissionState
    func prompt(_ kind: PermissionKind)
    func openSettings(_ kind: PermissionKind) -> Bool
    func relaunch() -> Bool
}

final class SystemPermissions: PermissionChecking {
    static let shared = SystemPermissions()

    static func isGranted(_ kind: PermissionKind) -> Bool { shared.state(kind) == .granted }

    func state(_ kind: PermissionKind) -> PermissionState {
        switch kind {
        case .screen:
            return CGPreflightScreenCaptureAccess() ? .granted : .denied
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        case .accessibility:
            return AXIsProcessTrusted() ? .granted : .denied
        }
    }

    func prompt(_ kind: PermissionKind) {
        switch kind {
        case .screen:
            let ok = CGRequestScreenCaptureAccess()
            AppLog.log("permissions: screen request returned \(ok ? "granted" : "not granted yet")")
        case .microphone:
            requestMicrophone { _ in }
        case .accessibility:
            if !AXTrust.promptOnce() { AppLog.log("permissions: accessibility prompt already shown this launch") }
        }
    }

    func requestMicrophone(_ answered: @escaping (Bool) -> Void) {
        AppLog.log("permissions: asking macOS for the microphone")
        AVCaptureDevice.requestAccess(for: .audio) { ok in
            AppLog.log("permissions: microphone prompt answered: \(ok ? "allowed" : "denied")")
            answered(ok)
        }
    }

    func openSettings(_ kind: PermissionKind) -> Bool {
        for u in kind.settingsURLs where NSWorkspace.shared.open(u) { return true }
        return false
    }

    func relaunch() -> Bool { AppRelaunch.now(why: "permissions") }
}

final class PermissionGuideModel: ObservableObject {
    static let resumeKey = "permissionGuide.resumeAt"

    static let order: [PermissionKind] = [.screen, .microphone, .accessibility]

    private let checker: PermissionChecking
    private let defaults: UserDefaults

    @Published private(set) var status: [PermissionKind: PermissionState] = [:]
    @Published private(set) var focus: PermissionKind?
    @Published private(set) var current: PermissionKind?
    @Published private(set) var confirming: PermissionKind?
    @Published private(set) var settingsOpened: Set<PermissionKind> = []
    @Published private(set) var openFailed = false
    @Published private(set) var awaitingPrompt = false

    private var prompted: Set<PermissionKind> = []

    init(checker: PermissionChecking = SystemPermissions.shared, defaults: UserDefaults = .standard) {
        self.checker = checker
        self.defaults = defaults
    }

    var resumeAt: PermissionKind? {
        get { defaults.string(forKey: Self.resumeKey).flatMap(PermissionKind.init(rawValue:)) }
        set {
            if let k = newValue { defaults.set(k.rawValue, forKey: Self.resumeKey) }
            else { defaults.removeObject(forKey: Self.resumeKey) }
        }
    }

    func refresh() {
        for k in Self.order { status[k] = checker.state(k) }
    }

    var summary: String { Self.order.map { "\($0.rawValue)=\(Self.word(status[$0]))" }.joined(separator: " ") }

    @discardableResult
    func ask(_ k: PermissionKind, why: String) -> Bool {
        refresh()
        confirming = nil
        openFailed = false
        let st = status[k] ?? .denied
        guard st != .granted else {
            current = nil
            awaitingPrompt = false
            AppLog.log("permissions: \(k.rawValue) already granted; not asking (\(why))")
            return false
        }
        focus = k
        current = k
        AppLog.log("permissions: asking for \(k.rawValue) only (\(why)); \(summary)")
        let promptable = k == .microphone ? st == .notDetermined : true
        if promptable, prompted.insert(k).inserted {
            AppLog.log("permissions: asking the system for \(k.rawValue)")
            checker.prompt(k)
        } else {
            AppLog.log("permissions: no system prompt for \(k.rawValue) (\(promptable ? "already shown this launch" : "answered before")); System Settings is the way")
        }
        awaitingPrompt = (k == .microphone && st == .notDetermined)
        return true
    }

    func overview(why: String) {
        refresh()
        focus = nil
        current = nil
        confirming = nil
        openFailed = false
        awaitingPrompt = false
        AppLog.log("permissions: overview opened (\(why)); \(summary)")
    }

    var isComplete: Bool { current == nil && confirming == nil }

    func tick() {
        if let done = confirming {
            confirming = nil
            current = nil
            AppLog.log("permissions: \(done.rawValue) done")
            return
        }
        refresh()
        guard let k = current else { return }
        let st = status[k] ?? .denied
        if st == .granted {
            confirming = k
            awaitingPrompt = false
            if resumeAt == k { resumeAt = nil }
            AppLog.log("permissions: \(k.rawValue) granted (checked)")
            return
        }
        let waiting = (k == .microphone && st == .notDetermined)
        if waiting != awaitingPrompt {
            awaitingPrompt = waiting
            AppLog.log("permissions: microphone \(waiting ? "waiting for the OS dialog" : "dialog answered, not granted: Settings is the way")")
        }
    }

    func openSettings() {
        guard let k = current else { return }
        let ok = checker.openSettings(k)
        settingsOpened.insert(k)
        openFailed = !ok
        AppLog.log(ok ? "permissions: opened System Settings for \(k.rawValue)"
                      : "permissions: FAILED to open System Settings for \(k.rawValue) (\(k.legacyURL.absoluteString))")
    }

    var offersRelaunch: Bool {
        current == .screen && settingsOpened.contains(.screen)
    }

    func relaunch() {
        resumeAt = current
        AppLog.log("permissions: quit & reopen requested at \(current?.rawValue ?? "-")")
        if !checker.relaunch() {
            resumeAt = nil
            AppLog.log("permissions: FAILED to relaunch (not running from a .app bundle)")
        }
    }

    static func word(_ s: PermissionState?) -> String {
        switch s {
        case .granted?: return "granted"
        case .notDetermined?: return "not-asked"
        default: return "off"
        }
    }

    func rowText(_ k: PermissionKind) -> String {
        if status[k] == .granted { return "On" }
        return current == k ? "Waiting for you" : "Off"
    }
}
