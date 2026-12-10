import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics

enum PermissionKind: String, CaseIterable {
    case audioCapture
    case screen
    case microphone
    case accessibility
    case songNames

    static func needed(for audio: MacAudio?) -> [PermissionKind] {
        (audio.map { [$0.permission] } ?? []) + [.microphone, .accessibility, .songNames]
    }


    static let needed = needed(for: MacAudio.current)

    var title: String {
        switch self {
        case .audioCapture: return "System Audio Recording"
        case .screen: return "Screen Recording"
        case .microphone: return "Microphone"
        case .accessibility: return "Accessibility"
        case .songNames: return "Song names from Spotify & browsers"
        }
    }

    var label: String {
        switch self {
        case .audioCapture: return "Mac audio · sound only"
        case .screen: return "Mac audio · Screen Recording"
        case .microphone: return "Microphone"
        case .accessibility: return "Accessibility"
        case .songNames: return "Song names · Spotify, browser tabs"
        }
    }

    var bullets: [String] {
        switch self {
        case .audioCapture, .screen: return ["Listen to anything playing", "BPM + key from your Mac"]
        case .microphone: return ["Listen to an input / interface"]
        case .accessibility: return ["Paste chords into your DAW", "Send BPM + key to the DAW"]
        case .songNames: return ["Names the song you're hearing"]
        }
    }

    var pane: String {
        guard self == .audioCapture else { return title }
        if #available(macOS 15.0, *) { return "Screen & System Audio Recording" }
        return "Screen Recording"
    }

    var hasAllowDialog: Bool { self == .audioCapture || self == .microphone }

    var hearsTheMac: Bool { self == .audioCapture || self == .screen }

    var feature: String {
        switch self {
        case .audioCapture, .screen: return "Listen to Mac audio"
        case .microphone: return "Listen to an input"
        case .accessibility: return "Send to your DAW"
        case .songNames: return "Song names"
        }
    }

    var instruction: String {
        switch self {
        case .audioCapture: return "System Settings: turn on Beat Key under System Audio Recording Only."
        case .songNames: return "Beat Key › Settings › Song names."
        default: return "System Settings: turn on Beat Key."
        }
    }

    var addByHand: String? {
        self == .microphone || self == .songNames ? nil : "Not listed? Click + and pick Beat Key."
    }

    var granted: String {
        self == .songNames ? "On. macOS asks once per player at the next Listen." : "Done. \(feature) works now."
    }

    var settingsAnchor: String {
        switch self {
        case .audioCapture, .screen: return "Privacy_ScreenCapture"
        case .microphone: return "Privacy_Microphone"
        case .accessibility: return "Privacy_Accessibility"
        case .songNames: return "Privacy_Automation"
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
    func recheck(_ kind: PermissionKind)
    func openSettings(_ kind: PermissionKind) -> Bool
    func relaunch() -> Bool
}

final class SystemPermissions: PermissionChecking {
    static let shared = SystemPermissions()

    static func isGranted(_ kind: PermissionKind) -> Bool { shared.state(kind) == .granted }

    func state(_ kind: PermissionKind) -> PermissionState {
        switch kind {
        case .audioCapture:
            return TapPermission.shared.state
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
        case .songNames:
            return LiveSettings.shared.songNames ? .granted : .notDetermined
        }
    }

    func prompt(_ kind: PermissionKind) {
        switch kind {
        case .audioCapture:
            TapPermission.shared.ask()
        case .screen:
            let ok = CGRequestScreenCaptureAccess()
            AppLog.log("permissions: screen request returned \(ok ? "granted" : "not granted yet")")
        case .microphone:
            requestMicrophone { _ in }
        case .accessibility:
            if !AXTrust.promptOnce() { AppLog.log("permissions: accessibility prompt already shown this launch") }
        case .songNames:
            LiveSettings.shared.songNames = true
        }
    }

    func recheck(_ kind: PermissionKind) {
        if kind == .audioCapture { TapPermission.shared.recheck() }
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
    static let answersKey = "permissionGuide.answers"

    enum Answer: String {
        case allowed
        case skipped
    }

    let order: [PermissionKind]

    private let checker: PermissionChecking
    private let defaults: UserDefaults

    @Published private(set) var status: [PermissionKind: PermissionState] = [:]
    @Published private(set) var focus: PermissionKind?
    @Published private(set) var current: PermissionKind?
    @Published private(set) var confirming: PermissionKind?
    @Published private(set) var settingsOpened: Set<PermissionKind> = []
    @Published private(set) var openFailed = false
    @Published private(set) var awaitingPrompt = false
    @Published private(set) var answers: [PermissionKind: Answer] = [:]

    private var prompted: Set<PermissionKind> = []

    init(checker: PermissionChecking = SystemPermissions.shared, defaults: UserDefaults = .standard,
         order: [PermissionKind] = PermissionKind.needed) {
        self.checker = checker
        self.defaults = defaults
        self.order = order
        answers = Self.load(defaults)
    }

    private static func load(_ d: UserDefaults) -> [PermissionKind: Answer] {
        var out: [PermissionKind: Answer] = [:]
        for (k, v) in (d.dictionary(forKey: answersKey) as? [String: String]) ?? [:] {
            if let kind = PermissionKind(rawValue: k), let a = Answer(rawValue: v) { out[kind] = a }
        }
        return out
    }

    private func answer(_ k: PermissionKind, _ a: Answer) {
        answers[k] = a
        defaults.set(Dictionary(uniqueKeysWithValues: answers.map { ($0.key.rawValue, $0.value.rawValue) }), forKey: Self.answersKey)
    }

    var resumeAt: PermissionKind? {
        get { defaults.string(forKey: Self.resumeKey).flatMap(PermissionKind.init(rawValue:)) }
        set {
            if let k = newValue { defaults.set(k.rawValue, forKey: Self.resumeKey) }
            else { defaults.removeObject(forKey: Self.resumeKey) }
        }
    }

    func refresh() {
        for k in order { status[k] = checker.state(k) }
    }

    var summary: String {
        order.map { "\($0.rawValue)=\(Self.word(status[$0]))\(answers[$0].map { "/\($0.rawValue)" } ?? "")" }.joined(separator: " ")
    }

    var unanswered: [PermissionKind] { order.filter { status[$0] != .granted && answers[$0] == nil } }

    @discardableResult
    func launch() -> Bool {
        if let k = resumeAt {
            resumeAt = nil
            AppLog.log("permissions: resuming \(k.rawValue) after Quit & Reopen")
            if !ask(k, why: "relaunch resume") { overview(why: "relaunch resume, \(k.rawValue) now on") }
            return true
        }
        refresh()
        let open = unanswered
        guard !open.isEmpty else {
            AppLog.log("permissions: nothing unanswered at launch; not showing the list; \(summary)")
            return false
        }
        overview(why: "launch, unanswered: \(open.map(\.rawValue).joined(separator: " "))")
        return true
    }

    func allow(_ k: PermissionKind) {
        refresh()
        confirming = nil
        openFailed = false
        current = k
        answer(k, .allowed)
        AppLog.log("permissions: ALLOW pressed for \(k.rawValue) in the list")
        fire(k)
    }

    func skip(_ k: PermissionKind) {
        answer(k, .skipped)
        if current == k { current = nil; awaitingPrompt = false; confirming = nil }
        AppLog.log("permissions: \(k.rawValue) skipped; not asked at launch again, a feature that needs it asks on use")
    }

    private func fire(_ k: PermissionKind) {
        let st = status[k] ?? .denied
        let promptable = k.hasAllowDialog ? st == .notDetermined : true
        if promptable, k == .songNames || prompted.insert(k).inserted {
            AppLog.log("permissions: asking the system for \(k.rawValue)")
            checker.prompt(k)
        } else {
            AppLog.log("permissions: no system prompt for \(k.rawValue) (\(promptable ? "already shown this launch" : "answered before")); System Settings is the way")
        }
        awaitingPrompt = k.hasAllowDialog && st == .notDetermined
    }

    @discardableResult
    func ask(_ k: PermissionKind, why: String) -> Bool {
        guard order.contains(k) else {
            AppLog.log("ERROR permissions: \(k.rawValue) is not used on this macOS; not asking (\(why)); used: \(order.map(\.rawValue).joined(separator: " "))")
            return false
        }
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
        fire(k)
        return true
    }

    func overview(why: String) {
        refresh()
        focus = nil
        current = nil
        confirming = nil
        openFailed = false
        awaitingPrompt = false
        AppLog.log("permissions: list opened (\(why)); \(summary)")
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
        if settingsOpened.contains(k) { checker.recheck(k) }
        let waiting = k.hasAllowDialog && st == .notDetermined
        if waiting != awaitingPrompt {
            awaitingPrompt = waiting
            AppLog.log("permissions: \(k.rawValue) \(waiting ? "waiting for the OS dialog" : "dialog answered, not granted: Settings is the way")")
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
        current.map { $0.hearsTheMac && settingsOpened.contains($0) } ?? false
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
        if current == k { return "Waiting for you" }
        return answers[k] == .skipped ? "Skipped" : "Off"
    }
}
