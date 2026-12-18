import AppKit
import SwiftUI
import XCTest
@testable import BeatKey

final class PermissionGuideTests: XCTestCase {
    final class Fake: PermissionChecking {
        var states: [PermissionKind: PermissionState] = [.screen: .denied, .microphone: .notDetermined, .accessibility: .denied]
        var prompts: [PermissionKind] = []
        var opened: [PermissionKind] = []
        var openWorks = true
        var relaunchWorks = true
        var relaunched = 0
        func state(_ k: PermissionKind) -> PermissionState { states[k] ?? .denied }
        func prompt(_ k: PermissionKind) { prompts.append(k) }
        func openSettings(_ k: PermissionKind) -> Bool { opened.append(k); return openWorks }
        func relaunch() -> Bool { relaunched += 1; return relaunchWorks }
    }

    private var lines: [String] = []
    private let lock = NSLock()

    override func setUp() {
        super.setUp()
        AppLog.sink = { [weak self] l in
            guard let self = self else { return }
            self.lock.lock(); self.lines.append(l); self.lock.unlock()
        }
    }

    override func tearDown() { AppLog.sink = nil; super.tearDown() }

    private func logged() -> [String] { lock.lock(); defer { lock.unlock() }; return lines }

    private func defaults() -> UserDefaults {
        let name = TestPrefs.name("beatkey-tests-")
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    private func make(_ f: Fake = Fake(), _ d: UserDefaults? = nil) -> (PermissionGuideModel, Fake, UserDefaults) {
        let dd = d ?? defaults()
        return (PermissionGuideModel(checker: f, defaults: dd), f, dd)
    }

    private var sourceDir: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/BeatKey").standardized
    }

    private func source(_ name: String) throws -> String {
        try String(contentsOf: sourceDir.appendingPathComponent(name), encoding: .utf8)
    }

    func testLaunchAsksForNothing() {
        let (m, f, _) = make()
        PermissionGuide(model: m).resumeAfterRelaunch()
        XCTAssertTrue(f.prompts.isEmpty)
        XCTAssertNil(m.current)
        XCTAssertTrue(logged().contains { $0.contains("nothing asked at launch") })
    }

    func testLaunchCodeOnlyResumesAQuitAndReopen() throws {
        let app = try source("BeatKeyApp.swift")
        XCTAssertTrue(app.contains("PermissionGuide.shared.resumeAfterRelaunch()"))
        XCTAssertFalse(app.contains("openAtLaunch"))
        XCTAssertFalse(app.contains("PermissionGuide.shared.need("))
    }

    func testEachFeatureAsksForExactlyItsPermission() throws {
        let wiring: [(String, PermissionKind)] = [
            ("Live/SystemAudio.swift", .screen), ("Live/AudioInput.swift", .microphone),
            ("DAWSend/DAWSend.swift", .accessibility), ("ChordIn/ChordIn.swift", .accessibility),
        ]
        for (file, kind) in wiring {
            let text = try source(file)
            XCTAssertTrue(text.contains("PermissionGuide.shared.need(.\(kind.rawValue),"), "\(file) asks for \(kind.rawValue)")
            for other in PermissionKind.allCases where other != kind {
                XCTAssertFalse(text.contains("need(.\(other.rawValue),"), "\(file) must not ask for \(other.rawValue)")
            }
        }
        for kind in PermissionKind.allCases {
            let (m, f, _) = make()
            XCTAssertTrue(m.ask(kind, why: "feature"))
            XCTAssertEqual(f.prompts, [kind])
            XCTAssertEqual(m.current, kind)
            XCTAssertEqual(m.focus, kind)
        }
    }

    func testGrantedPermissionIsNeverAskedAgain() {
        let (m, f, _) = make()
        for k in PermissionKind.allCases { f.states[k] = .granted }
        for k in PermissionKind.allCases {
            XCTAssertFalse(m.ask(k, why: "feature"), k.rawValue)
            m.tick()
        }
        XCTAssertTrue(f.prompts.isEmpty)
        XCTAssertNil(m.current)
        XCTAssertTrue(logged().contains { $0.contains("screen already granted; not asking") })
    }

    func testGrantWhileAskingIsConfirmedThenNotAskedAgain() {
        let (m, f, _) = make()
        m.ask(.accessibility, why: "Send to DAW")
        f.states[.accessibility] = .granted
        m.tick()
        XCTAssertEqual(m.confirming, .accessibility)
        XCTAssertEqual(m.status[.accessibility], .granted)
        m.tick()
        XCTAssertNil(m.confirming)
        XCTAssertNil(m.current, "never moves on to another permission")
        XCTAssertEqual(m.focus, .accessibility)
        XCTAssertFalse(m.ask(.accessibility, why: "Send to DAW again"))
        XCTAssertEqual(f.prompts, [.accessibility])
        XCTAssertTrue(logged().contains { $0.contains("accessibility granted") })
    }

    func testSystemPromptIsShownOncePerLaunch() {
        let (m, f, _) = make()
        m.ask(.screen, why: "Listen")
        m.tick()
        m.ask(.screen, why: "Listen again")
        XCTAssertEqual(f.prompts, [.screen])
        XCTAssertTrue(logged().contains { $0.contains("no system prompt for screen (already shown this launch)") })
    }

    func testMicrophoneAsksTheOSDialogFirstAndOnlyThenSettings() {
        let (m, f, _) = make()
        m.ask(.microphone, why: "Listen on an input")
        XCTAssertEqual(f.prompts, [.microphone])
        XCTAssertTrue(m.awaitingPrompt)
        f.states[.microphone] = .denied
        m.tick()
        XCTAssertFalse(m.awaitingPrompt)
        XCTAssertEqual(m.current, .microphone, "denied stays open: Settings is the way")
        m.openSettings()
        XCTAssertEqual(f.opened, [.microphone])
    }

    func testDeniedMicrophoneIsNeverPrompted() {
        let (m, f, _) = make()
        f.states[.microphone] = .denied
        m.ask(.microphone, why: "Listen on an input")
        XCTAssertEqual(m.current, .microphone)
        XCTAssertTrue(f.prompts.isEmpty)
        XCTAssertFalse(m.awaitingPrompt)
    }

    func testOverviewAsksForNothingUntilAClick() {
        let (m, f, _) = make()
        m.overview(why: "menu")
        for _ in 0..<3 { m.tick() }
        XCTAssertTrue(f.prompts.isEmpty)
        XCTAssertNil(m.current)
        XCTAssertNil(m.focus)
        XCTAssertEqual(m.status[.screen], .denied)
        XCTAssertTrue(m.ask(.microphone, why: "permissions window"))
        XCTAssertEqual(f.prompts, [.microphone])
        XCTAssertTrue(logged().contains { $0.contains("overview opened (menu); screen=off microphone=not-asked accessibility=off") })
    }

    func testOpenSettingsFailureIsShownAndLogged() {
        let (m, f, _) = make()
        f.openWorks = false
        m.ask(.screen, why: "test")
        m.openSettings()
        XCTAssertTrue(m.openFailed)
        XCTAssertTrue(logged().contains { $0.contains("FAILED to open System Settings for screen") })
    }

    func testRelaunchOnlyOffersAfterSettingsForScreen() {
        let (m, f, _) = make()
        m.ask(.screen, why: "test")
        XCTAssertFalse(m.offersRelaunch)
        m.openSettings()
        XCTAssertTrue(m.offersRelaunch)
        m.relaunch()
        XCTAssertEqual(f.relaunched, 1)
        XCTAssertEqual(m.resumeAt, .screen)
        f.states[.screen] = .granted
        m.tick()
        XCTAssertNil(m.resumeAt, "a grant clears the pending resume")
    }

    func testFailedRelaunchClearsResume() {
        let (m, f, _) = make()
        f.relaunchWorks = false
        m.ask(.screen, why: "test")
        m.relaunch()
        XCTAssertNil(m.resumeAt)
        XCTAssertTrue(logged().contains { $0.contains("FAILED to relaunch") })
    }

    func testResumeAfterRelaunchAsksOnlyForThatPermission() {
        let (m, f, d) = make()
        m.ask(.screen, why: "test")
        m.openSettings()
        m.relaunch()
        let next = PermissionGuideModel(checker: f, defaults: d)
        XCTAssertEqual(next.resumeAt, .screen)
        f.prompts = []
        next.ask(.screen, why: "relaunch resume")
        XCTAssertEqual(f.prompts, [.screen])
        XCTAssertEqual(next.current, .screen)
    }

    func testSettingsURLs() {
        XCTAssertEqual(PermissionKind.screen.legacyURL.absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        XCTAssertEqual(PermissionKind.microphone.legacyURL.absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
        XCTAssertEqual(PermissionKind.accessibility.legacyURL.absoluteString,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
        XCTAssertTrue(PermissionKind.screen.modernURL.absoluteString.hasSuffix(".extension?Privacy_ScreenCapture"))
        XCTAssertEqual(PermissionKind.screen.settingsURLs.last, PermissionKind.screen.legacyURL)
    }

    func testScreenTitleIsTheNameMacOSShows() {
        if #available(macOS 15.0, *) {
            XCTAssertEqual(PermissionKind.screen.title, "Screen & System Audio Recording")
        } else {
            XCTAssertEqual(PermissionKind.screen.title, "Screen Recording")
        }
        XCTAssertTrue(SystemAudioCapture.permissionText.hasSuffix(PermissionKind.screen.title.uppercased()))
        XCTAssertNotNil(PermissionKind.screen.addByHand)
        XCTAssertNotNil(PermissionKind.accessibility.addByHand)
        XCTAssertNil(PermissionKind.microphone.addByHand)
    }

    func testSongNamesFromPlayersAreOffUntilTurnedOn() {
        let d = defaults()
        let s = LiveSettings(defaults: d, systemAvailable: true)
        XCTAssertFalse(s.songNames)
        s.songNames = true
        XCTAssertTrue(LiveSettings(defaults: d, systemAvailable: true).songNames)
        XCTAssertTrue(logged().contains { $0.contains("song names from Spotify and browser tabs on") })
    }

    @MainActor
    func testRenderPermissionWindow() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        Pocket.snapshot = true
        defer { Pocket.snapshot = false }
        let out = try SnapshotOutput.folder(for: self)
        func save(_ m: PermissionGuideModel, _ name: String) throws {
            let r = ImageRenderer(content: PermissionGuideView(model: m, close: {})
                .background(Color(nsColor: NSColor(srgbRed: 8 / 255, green: 8 / 255, blue: 10 / 255, alpha: 1)))
                .environment(\.colorScheme, .dark))
            r.scale = 2
            let cg = try XCTUnwrap(r.cgImage)
            try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
                .write(to: out.appendingPathComponent("perms-0193-\(name).png"))
        }
        var (m, f, _) = make()
        m.ask(.screen, why: "Listen")
        try save(m, "a-screen-ask")
        m.openSettings()
        try save(m, "b-screen-after-settings")
        f.states[.screen] = .granted
        m.tick()
        try save(m, "c-screen-granted")
        (m, f, _) = make()
        m.ask(.microphone, why: "Listen on an input")
        try save(m, "d-microphone-popup")
        (m, f, _) = make()
        m.ask(.accessibility, why: "Send to DAW")
        try save(m, "e-accessibility-ask")
        (m, f, _) = make()
        f.states[.microphone] = .granted
        m.overview(why: "menu")
        try save(m, "f-overview")
    }
}
