import AppKit
import SwiftUI
import XCTest
@testable import BeatKey

final class PermissionGuideTests: XCTestCase {
    final class Fake: PermissionChecking {
        var states: [PermissionKind: PermissionState] = [.audioCapture: .notDetermined, .screen: .denied,
                                                         .microphone: .notDetermined, .accessibility: .denied]
        var prompts: [PermissionKind] = []
        var rechecks: [PermissionKind] = []
        var opened: [PermissionKind] = []
        var openWorks = true
        var grantsOnPrompt = false
        var relaunchWorks = true
        var relaunched = 0
        var asking = true
        func state(_ k: PermissionKind) -> PermissionState { states[k] ?? .denied }
        func prompt(_ k: PermissionKind) { prompts.append(k); asking = true; if grantsOnPrompt { states[k] = .granted } }
        func recheck(_ k: PermissionKind) { rechecks.append(k) }
        func isAsking(_ k: PermissionKind) -> Bool { asking }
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

    private static let screenMac = PermissionKind.needed(for: .screen)
    private static let tapMac = PermissionKind.needed(for: .tap)

    private func make(_ f: Fake = Fake(), _ d: UserDefaults? = nil,
                      order: [PermissionKind] = PermissionGuideTests.screenMac) -> (PermissionGuideModel, Fake, UserDefaults) {
        let dd = d ?? defaults()
        return (PermissionGuideModel(checker: f, defaults: dd, order: order), f, dd)
    }

    private var sourceDir: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/BeatKey").standardized
    }

    private func source(_ name: String) throws -> String {
        try String(contentsOf: sourceDir.appendingPathComponent(name), encoding: .utf8)
    }

    func testFirstLaunchShowsEveryPermissionAtOnceAndAsksNothingUntilAClick() {
        let (m, f, _) = make(order: Self.tapMac)
        XCTAssertTrue(m.launch())
        XCTAssertNil(m.focus)
        XCTAssertNil(m.current)
        XCTAssertEqual(m.unanswered, [.audioCapture, .microphone, .accessibility, .songNames])
        for _ in 0..<3 { m.reread("test") }
        XCTAssertTrue(f.prompts.isEmpty, "nothing pops up before ALLOW")
        XCTAssertTrue(logged().contains { $0.contains("permissions: list opened (launch, unanswered: audioCapture microphone accessibility songNames)") })
        m.allow(.audioCapture)
        XCTAssertEqual(f.prompts, [.audioCapture])
        XCTAssertEqual(m.current, .audioCapture)
        XCTAssertTrue(m.awaitingPrompt)
        f.states[.audioCapture] = .granted
        m.reread("test")
        XCTAssertEqual(m.confirming, .audioCapture)
        XCTAssertNil(m.current)
        m.skip(.microphone)
        m.allow(.songNames)
        XCTAssertEqual(f.prompts, [.audioCapture, .songNames])
        XCTAssertEqual(m.rowText(.microphone), "Skipped")
        XCTAssertEqual(m.rowText(.audioCapture), "On")
        let log = logged()
        for line in ["permissions: ALLOW pressed for audioCapture in the list", "permissions: asking the system for audioCapture",
                     "permissions: audioCapture granted (checked)",
                     "permissions: microphone skipped; not asked at launch again", "permissions: asking the system for songNames"] {
            XCTAssertTrue(log.contains { $0.contains(line) }, line)
        }
    }

    func testNoneIsRequiredAllSkippedStillOpensAndListens() {
        let d = defaults()
        let (m, f, _) = make(Fake(), d, order: Self.tapMac)
        m.launch()
        for k in Self.tapMac { m.skip(k) }
        XCTAssertTrue(f.prompts.isEmpty)
        XCTAssertNil(m.current)
        let pipe = LiveTests.FakePipe(), cap = LiveTests.FakeCapture()
        let c = LiveController(settings: LiveSettings(defaults: defaults(), systemAvailable: true),
                               launch: { _, _, _ in pipe }, makeCapture: { _ in cap })
        c.start()
        XCTAssertEqual(c.state, .listening, "skipping every permission blocks nothing at launch")
        c.stop()
    }

    func testGrantedOrSkippedIsNeverAskedAtLaunchAgain() {
        let d = defaults()
        let f = Fake()
        for k in PermissionKind.allCases { f.states[k] = .granted }
        let (m, _, _) = make(f, d, order: Self.tapMac)
        XCTAssertFalse(m.launch())
        XCTAssertTrue(logged().contains { $0.contains("permissions: nothing unanswered at launch; not showing the list") })
        f.states[.accessibility] = .denied
        f.states[.songNames] = .notDetermined
        let (a, _, _) = make(f, d, order: Self.tapMac)
        XCTAssertTrue(a.launch())
        XCTAssertEqual(a.unanswered, [.accessibility, .songNames])
        a.skip(.accessibility)
        a.allow(.songNames)
        f.states[.songNames] = .denied
        let (b, _, _) = make(f, d, order: Self.tapMac)
        XCTAssertFalse(b.launch(), "skipped or allowed before: the list stays shut")
        XCTAssertEqual(f.prompts, [.songNames])
        XCTAssertTrue(b.ask(.accessibility, why: "Send to DAW"), "a feature still asks on use")
        XCTAssertEqual(f.prompts, [.songNames, .accessibility])
    }

    func testEveryRowSaysWhatItUnlocksInAFewWords() {
        for k in PermissionKind.allCases {
            XCTAssertFalse(k.bullets.isEmpty, k.rawValue)
            XCTAssertLessThanOrEqual(k.bullets.count, 3, k.rawValue)
            for b in k.bullets {
                XCTAssertLessThanOrEqual(b.split(separator: " ").count, 9, b)
                XCTAssertFalse(b.hasSuffix("."), b)
            }
        }
        XCTAssertEqual(PermissionKind.audioCapture.bullets, ["Listen to anything playing"])
        XCTAssertEqual(PermissionKind.screen.bullets, ["Listen to anything playing"])
        XCTAssertEqual(PermissionKind.microphone.bullets, ["Listen to an input / interface"])
        XCTAssertEqual(PermissionKind.accessibility.bullets, ["Paste chords into your DAW", "Send BPM + key to the DAW"])
        XCTAssertEqual(PermissionKind.songNames.bullets, ["Song name from Spotify / browser tabs"])
    }

    func testSongNamesStaysOffUnlessAllowed() {
        let k = PermissionKind.songNames
        XCTAssertNil(k.addByHand)
        XCTAssertEqual(k.settingsAnchor, "Privacy_Automation")
        XCTAssertFalse(k.hasAllowDialog)
        XCTAssertFalse(LiveSettings(defaults: defaults(), systemAvailable: true).songNames)
        let (m, f, _) = make(order: Self.tapMac)
        m.launch()
        m.skip(.songNames)
        XCTAssertTrue(f.prompts.isEmpty, "skipped: never turned on")
        XCTAssertEqual(m.rowText(.songNames), "Skipped")
    }

    func testLaunchAfterQuitAndReopenResumesOnlyThatOne() {
        let (m, f, d) = make(order: Self.tapMac)
        m.ask(.audioCapture, why: "Listen")
        m.openSettings()
        m.relaunch()
        let next = PermissionGuideModel(checker: f, defaults: d, order: Self.tapMac)
        f.prompts = []
        XCTAssertTrue(next.launch())
        XCTAssertEqual(next.current, .audioCapture)
        XCTAssertEqual(next.focus, .audioCapture)
        XCTAssertNil(next.resumeAt)
    }

    func testLaunchCodeOpensTheList() throws {
        let app = try source("BeatKeyApp.swift")
        XCTAssertTrue(app.contains("PermissionGuide.shared.atLaunch()"))
        XCTAssertTrue(app.contains("LiveController(settings: LiveSettings.shared,"))
        XCTAssertFalse(app.contains("PermissionGuide.shared.need("))
    }

    func testEachFeatureAsksForExactlyItsPermission() throws {
        let wiring: [(String, PermissionKind)] = [
            ("Live/SystemAudio.swift", .screen), ("Live/TapCapture.swift", .audioCapture), ("Live/AudioInput.swift", .microphone),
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
            let (m, f, _) = make(order: PermissionKind.allCases)
            XCTAssertTrue(m.ask(kind, why: "feature"))
            XCTAssertEqual(f.prompts, [kind])
            XCTAssertEqual(m.current, kind)
            XCTAssertEqual(m.focus, kind)
        }
    }

    func testGrantedPermissionIsNeverAskedAgain() {
        let (m, f, _) = make(order: PermissionKind.allCases)
        for k in PermissionKind.allCases { f.states[k] = .granted }
        for k in PermissionKind.allCases {
            XCTAssertFalse(m.ask(k, why: "feature"), k.rawValue)
            m.reread("test")
        }
        XCTAssertTrue(f.prompts.isEmpty)
        XCTAssertNil(m.current)
        XCTAssertTrue(logged().contains { $0.contains("screen already granted; not asking") })
    }

    func testGrantWhileAskingIsConfirmedThenNotAskedAgain() {
        let (m, f, _) = make()
        m.ask(.accessibility, why: "Send to DAW")
        f.states[.accessibility] = .granted
        m.reread("test")
        XCTAssertEqual(m.confirming, .accessibility)
        XCTAssertEqual(m.status[.accessibility], .granted)
        m.reread("test")
        XCTAssertEqual(m.confirming, .accessibility, "the confirmation stays until J acts, however many events come")
        XCTAssertNil(m.current, "never moves on to another permission")
        XCTAssertEqual(m.focus, .accessibility)
        XCTAssertFalse(m.ask(.accessibility, why: "Send to DAW again"))
        XCTAssertEqual(f.prompts, [.accessibility])
        XCTAssertTrue(logged().contains { $0.contains("accessibility granted") })
    }

    func testSystemPromptIsShownOncePerLaunch() {
        let (m, f, _) = make()
        m.ask(.screen, why: "Listen")
        m.reread("test")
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
        m.reread("test")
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
        for _ in 0..<3 { m.reread("test") }
        XCTAssertTrue(f.prompts.isEmpty)
        XCTAssertNil(m.current)
        XCTAssertNil(m.focus)
        XCTAssertEqual(m.status[.screen], .denied)
        XCTAssertTrue(m.ask(.microphone, why: "permissions window"))
        XCTAssertEqual(f.prompts, [.microphone])
        XCTAssertTrue(logged().contains { $0.contains("list opened (menu); screen=off microphone=not-asked accessibility=off") })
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
        m.reread("test")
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
        let next = PermissionGuideModel(checker: f, defaults: d, order: Self.screenMac)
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

    private static let macOS27_2 = [
        "SCREEN_CAPTURE_HEADER": "Screen & System Audio Recording",
        "AUDIO_CAPTURE_HEADER": "System Audio Recording Only",
        "MICROPHONE": "Microphone",
        "ACCESSIBILITY": "Device Control and Data Access",
        "AUTOMATION": "Automation",
    ]

    private func os(_ major: Int, _ minor: Int) -> OperatingSystemVersion {
        OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
    }

    func testRowTitlesAreThePrivacyPageNamesMacOSShows() {
        let n = PrivacyPageNames(table: Self.macOS27_2, os: os(27, 2))
        XCTAssertEqual(PermissionKind.accessibility.title(n), "Device Control and Data Access")
        XCTAssertEqual(PermissionKind.audioCapture.title(n), "Screen & System Audio Recording")
        XCTAssertEqual(n.name(.audioOnly), "System Audio Recording Only")
        XCTAssertEqual(PermissionKind.microphone.title(n), "Microphone")
        XCTAssertEqual(PermissionKind.songNames.title(n), "Automation")
    }

    func testOlderMacsWithoutTheNameTableFallBackToTheirOwnNamesAndSaySo() {
        var said: [String] = []
        AppLog.sink = { said.append($0) }
        defer { AppLog.sink = nil }
        let sonoma = PrivacyPageNames(table: nil, os: os(14, 1))
        XCTAssertEqual(PermissionKind.screen.title(sonoma), "Screen Recording")
        XCTAssertEqual(PermissionKind.accessibility.title(sonoma), "Accessibility")
        XCTAssertEqual(PermissionKind.accessibility.title(sonoma), "Accessibility")
        XCTAssertEqual(PermissionKind.songNames.title(sonoma), "Automation")
        XCTAssertEqual(PermissionKind.microphone.title(sonoma), "Microphone")
        let tahoe = PrivacyPageNames(table: [:], os: os(15, 0))
        XCTAssertEqual(PermissionKind.audioCapture.title(tahoe), "Screen & System Audio Recording")
        XCTAssertEqual(tahoe.name(.audioOnly), "System Audio Recording Only")
        XCTAssertEqual(said.filter { $0.contains("gives no name for ACCESSIBILITY") }.count, 1, "\(said)")
        XCTAssertTrue(said.contains { $0.contains("macOS 14.1 gives no name for ACCESSIBILITY (no ") && $0.hasSuffix("using \"Accessibility\"") }, "\(said)")
        XCTAssertTrue(said.contains { $0.contains("macOS 15.0 gives no name for SCREEN_CAPTURE_HEADER (key missing)") }, "\(said)")
    }

    func testThisMacsTableGivesEveryRowItsName() throws {
        let table = try XCTUnwrap(PrivacyPageNames.load(languages: ["en"]), "no \(PrivacyPageNames.tablePath)")
        for p in PrivacyPageNames.Page.allCases {
            XCTAssertFalse((table[p.rawValue] ?? "").isEmpty, p.rawValue)
        }
        let v = ProcessInfo.processInfo.operatingSystemVersion
        if (v.majorVersion, v.minorVersion) == (27, 2) {
            XCTAssertEqual(table["ACCESSIBILITY"], "Device Control and Data Access")
            XCTAssertEqual(table["AUDIO_CAPTURE_HEADER"], "System Audio Recording Only")
            XCTAssertEqual(table["SCREEN_CAPTURE_HEADER"], "Screen & System Audio Recording")
            XCTAssertEqual(table["AUTOMATION"], "Automation")
        }
        XCTAssertNil(PrivacyPageNames.load(path: "/nonexistent/Localizable.loctable"))
    }

    func testTitlesAreTheNamesMacOSShows() {
        let a = PermissionKind.audioCapture
        XCTAssertEqual(a.title, PrivacyPageNames.system.name(.screen))
        XCTAssertTrue(a.instruction.hasSuffix("under \(PrivacyPageNames.system.name(.audioOnly))."))
        XCTAssertEqual(a.settingsAnchor, "Privacy_ScreenCapture")
        XCTAssertTrue(SystemAudioCapture.permissionText.hasSuffix("PRIVACY & SECURITY › \(PermissionKind.screen.title.uppercased())"))
        XCTAssertTrue(MacAudio.tap.permissionText.hasSuffix("PRIVACY & SECURITY › \(a.title.uppercased())"))
        XCTAssertNotNil(PermissionKind.screen.addByHand)
        XCTAssertNotNil(PermissionKind.accessibility.addByHand)
        XCTAssertNil(PermissionKind.microphone.addByHand)
    }

    func testEachMacOSListsOnlyItsOwnMacAudioPermission() {
        XCTAssertEqual(PermissionKind.needed(for: .tap), [.audioCapture, .microphone, .accessibility, .songNames])
        XCTAssertEqual(PermissionKind.needed(for: .screen), [.screen, .microphone, .accessibility, .songNames])
        XCTAssertEqual(PermissionKind.needed(for: nil), [.microphone, .accessibility, .songNames])
        XCTAssertEqual(PermissionKind.needed, PermissionKind.needed(for: MacAudio.current))
        XCTAssertEqual(PermissionGuideModel(checker: Fake(), defaults: defaults()).order, PermissionKind.needed)
    }

    func testTapMacNeverAsksForScreenRecording() {
        let (m, f, _) = make(order: Self.tapMac)
        XCTAssertFalse(m.ask(.screen, why: "Listen on Mac audio"))
        XCTAssertTrue(f.prompts.isEmpty)
        XCTAssertNil(m.current)
        XCTAssertTrue(logged().contains { $0.contains("ERROR permissions: screen is not used on this macOS; not asking") })
        m.overview(why: "menu")
        XCTAssertNil(m.status[.screen])
        XCTAssertTrue(logged().contains { $0.contains("list opened (menu); audioCapture=not-asked microphone=not-asked accessibility=off") })
        XCTAssertTrue(m.ask(.audioCapture, why: "Listen on Mac audio"))
        XCTAssertEqual(f.prompts, [.audioCapture])
    }

    func testScreenMacNeverAsksForSystemAudioRecording() {
        let (m, f, _) = make(order: Self.screenMac)
        XCTAssertFalse(m.ask(.audioCapture, why: "Listen on Mac audio"))
        XCTAssertTrue(f.prompts.isEmpty)
        XCTAssertTrue(m.ask(.screen, why: "Listen on Mac audio"))
        XCTAssertEqual(f.prompts, [.screen])
    }

    func testSystemAudioRecordingAsksTheOSDialogOnceThenSettings() {
        let (m, f, _) = make(order: Self.tapMac)
        XCTAssertTrue(m.ask(.audioCapture, why: "permissions window"))
        XCTAssertEqual(f.prompts, [.audioCapture])
        XCTAssertTrue(m.awaitingPrompt)
        m.reread("test")
        XCTAssertTrue(f.rechecks.isEmpty, "the pop-up is up: nothing else opens a tap")
        f.states[.audioCapture] = .denied
        m.reread("test")
        XCTAssertFalse(m.awaitingPrompt)
        XCTAssertEqual(m.current, .audioCapture)
        XCTAssertTrue(logged().contains { $0.contains("audioCapture dialog answered, not granted: Settings is the way") })
        m.ask(.audioCapture, why: "Listen again")
        XCTAssertEqual(f.prompts, [.audioCapture], "a refusal is never prompted again")
        m.openSettings()
        XCTAssertEqual(f.opened, [.audioCapture])
        XCTAssertTrue(m.offersRelaunch)
        m.reread("test")
        XCTAssertEqual(f.rechecks, [.audioCapture])
        f.states[.audioCapture] = .granted
        m.reread("test")
        XCTAssertEqual(m.confirming, .audioCapture)
        XCTAssertTrue(logged().contains { $0.contains("audioCapture granted (checked)") })
    }

    func testAnAskThatEndsWithoutAnAnswerCanBeAskedAgain() {
        let (m, f, _) = make(order: Self.tapMac)
        m.ask(.audioCapture, why: "Listen on Mac audio")
        XCTAssertTrue(m.awaitingPrompt)
        f.asking = false
        m.reread("system answered or a permission changed")
        XCTAssertFalse(m.awaitingPrompt)
        XCTAssertNil(m.current)
        XCTAssertNil(m.focus, "the list shows ALLOW again")
        XCTAssertTrue(logged().contains { $0.contains("no answer for audioCapture") })
        XCTAssertFalse(logged().contains { $0.contains("Settings is the way") })
        m.allow(.audioCapture)
        XCTAssertEqual(f.prompts, [.audioCapture, .audioCapture])
        XCTAssertTrue(m.awaitingPrompt)
    }

    func testAskingAgainOnUseAfterNoAnswerPromptsAgain() {
        let (m, f, _) = make(order: Self.tapMac)
        m.ask(.audioCapture, why: "Listen on Mac audio")
        f.asking = false
        m.ask(.audioCapture, why: "Listen on Mac audio")
        XCTAssertEqual(f.prompts, [.audioCapture, .audioCapture])
        XCTAssertTrue(m.awaitingPrompt)
    }

    func testTapPathNeverTouchesScreenRecording() throws {
        for file in ["Live/TapCapture.swift", "Live/TapRig.swift", "Live/CoreAudioTaps.swift", "Live/MacAudio.swift",
                     "Permissions/TapPermission.swift"] {
            let text = try source(file)
            for banned in ["CGRequestScreenCaptureAccess", "CGPreflightScreenCaptureAccess", "ScreenCaptureKit",
                           "need(.screen", "SystemAudioCapture"] where !(file == "Live/MacAudio.swift" && banned == "SystemAudioCapture") {
                XCTAssertFalse(text.contains(banned), "\(file) uses \(banned)")
            }
        }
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
            let r = ImageRenderer(content: PermissionGuide.rootView(model: m, close: {})
                .background(Plate.backdrop.color)
                .environment(\.colorScheme, .dark))
            r.scale = 2
            let cg = try XCTUnwrap(r.cgImage)
            try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
                .write(to: out.appendingPathComponent("perms-0194-\(name).png"))
        }
        var (m, f, _) = make()
        m.ask(.screen, why: "Listen")
        try save(m, "a-screen-ask")
        m.openSettings()
        try save(m, "b-screen-after-settings")
        f.states[.screen] = .granted
        m.reread("test")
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
        (m, f, _) = make(order: Self.tapMac)
        m.ask(.audioCapture, why: "Listen")
        try save(m, "g-audio-popup")
        f.states[.audioCapture] = .denied
        m.reread("test")
        m.openSettings()
        try save(m, "h-audio-after-settings")
        (m, f, _) = make(order: Self.tapMac)
        f.states[.microphone] = .granted
        m.overview(why: "menu")
        try save(m, "i-overview-tap-mac")
        (m, f, _) = make(order: Self.tapMac)
        m.launch()
        try save(m, "a-first-launch-nothing-answered")
        m.allow(.audioCapture)
        try save(m, "a2-audio-popup")
        f.states[.audioCapture] = .denied
        m.reread("test")
        m.openSettings()
        try save(m, "a3-audio-settings-in-list")
        f.states[.audioCapture] = .granted
        m.reread("test")
        m.allow(.accessibility)
        f.states[.accessibility] = .granted
        m.reread("test")
        m.skip(.songNames)
        try save(m, "b-two-allowed-one-skipped")
        m.skip(.microphone)
        try save(m, "c-all-done")
    }

    private func settle(_ done: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !done() && Date() < deadline { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)) }
    }

    private func watched(_ m: PermissionGuideModel) -> (PermissionEvents, NotificationCenter, NotificationCenter, NSWindow) {
        let c = NotificationCenter(), dist = NotificationCenter()
        let e = PermissionEvents(center: c, distributed: dist)
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.titled], backing: .buffered, defer: false)
        e.start(window: w) { m.reread($0) }
        addTeardownBlock { e.stop() }
        return (e, c, dist, w)
    }

    func testEveryEventThatCanChangeAPermissionRereadsIt() {
        let (m, f, _) = make()
        m.ask(.accessibility, why: "Send to DAW")
        let (_, center, dist, win) = watched(m)
        let events: [(String, () -> Void)] = [
            ("app became active", { center.post(name: NSApplication.didBecomeActiveNotification, object: NSApp) }),
            ("window became key", { center.post(name: NSWindow.didBecomeKeyNotification, object: win) }),
            ("system answered or a permission changed", { center.post(name: PermissionEvents.changed, object: nil) }),
            ("accessibility trust changed", { dist.post(name: PermissionEvents.accessibilityTrust, object: nil) }),
        ]
        for (name, post) in events {
            f.states[.accessibility] = .denied
            m.ask(.accessibility, why: "again")
            f.states[.accessibility] = .granted
            post()
            settle { m.confirming == .accessibility }
            XCTAssertEqual(m.confirming, .accessibility, name)
            XCTAssertTrue(logged().contains { $0.contains("re-read on \(name)") }, name)
        }
    }

    func testAnotherWindowBecomingKeyDoesNotReread() {
        let (m, f, _) = make()
        m.ask(.accessibility, why: "Send to DAW")
        let (_, center, _, _) = watched(m)
        let other = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        f.states[.accessibility] = .granted
        center.post(name: NSWindow.didBecomeKeyNotification, object: other)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertNil(m.confirming)
    }

    func testClosedWindowStopsListening() {
        let (m, f, _) = make()
        m.ask(.accessibility, why: "Send to DAW")
        let (e, center, _, _) = watched(m)
        XCTAssertTrue(e.isListening)
        e.stop()
        XCTAssertFalse(e.isListening)
        f.states[.accessibility] = .granted
        center.post(name: NSApplication.didBecomeActiveNotification, object: NSApp)
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertNil(m.confirming)
    }

    func testAllowClickRereadsWhenThePromptReturnsAnAnswer() {
        let f = Fake()
        f.grantsOnPrompt = true
        let (m, _, _) = make(f)
        m.allow(.accessibility)
        XCTAssertEqual(m.confirming, .accessibility, "no timer: the click itself re-reads")
        XCTAssertNil(m.current)
        XCTAssertTrue(logged().contains { $0.contains("re-read on ALLOW click") })
    }

    func testAskRereadsRightAfterThePromptReturns() {
        let f = Fake()
        f.grantsOnPrompt = true
        let (m, _, _) = make(f)
        XCTAssertTrue(m.ask(.accessibility, why: "Send to DAW"))
        XCTAssertEqual(m.confirming, .accessibility)
        XCTAssertTrue(logged().contains { $0.contains("re-read on system prompt returned") })
    }

    func testBackToBackEventsKeepTheConfirmationUp() {
        let (m, f, _) = make()
        m.ask(.accessibility, why: "Send to DAW")
        f.states[.accessibility] = .granted
        m.reread("app became active")
        m.reread("window became key")
        XCTAssertEqual(m.confirming, .accessibility)
        XCTAssertEqual(logged().filter { $0.contains("accessibility granted (checked)") }.count, 1)
    }

    func testSettingsReturnRechecksTheTapOnEveryEventNotOnAClock() {
        let (m, f, _) = make(order: Self.tapMac)
        m.ask(.audioCapture, why: "Listen")
        f.states[.audioCapture] = .denied
        m.reread("system answered or a permission changed")
        m.openSettings()
        XCTAssertTrue(f.rechecks.isEmpty)
        m.reread("app became active")
        XCTAssertEqual(f.rechecks, [.audioCapture])
    }

    func testTheTapsAnswerAnnouncesItself() {
        let d = defaults()
        let p = TapPermission(hardware: nil, defaults: d)
        let heard = expectation(forNotification: PermissionEvents.changed, object: nil)
        p.record(granted: true)
        wait(for: [heard], timeout: 5)
        let none = expectation(forNotification: PermissionEvents.changed, object: nil)
        none.isInverted = true
        p.record(granted: true)
        wait(for: [none], timeout: 0.3)
    }

    func testNothingInThePermissionsWindowPollsOrCarriesItsOwnPalette() throws {
        let window = try source("Permissions/PermissionGuideWindow.swift")
        let model = try source("Permissions/PermissionGuide.swift")
        for text in [window, model] {
            XCTAssertFalse(text.contains("Timer"), "a timer polls")
            XCTAssertFalse(text.contains("startPolling"))
            XCTAssertFalse(text.contains("func tick"))
        }
        XCTAssertFalse(window.contains("Palette(accent"), "the window gets its palette from paletteRoot, not its own")
        XCTAssertFalse(window.contains(".environment(\\.palette"))
        XCTAssertTrue(window.contains(".paletteRoot(display: .shared)"))
        XCTAssertTrue(model.contains("requestMicrophone { _ in PermissionEvents.announce() }"))
    }

    @MainActor
    func testHelpCardInThePermissionWindowFollowsTheColourPick() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        Pocket.snapshot = true
        let helpWas = HelpSettings.shared.isOn
        HelpSettings.shared.isOn = true
        let green = Accent(40, 220, 90)
        AccentSettings.shared.set(green)
        addTeardownBlock {
            Pocket.snapshot = false
            HelpSettings.shared.isOn = helpWas
            AccentSettings.shared.reset()
        }
        let out = try SnapshotOutput.folder(for: self)
        let (m, _, _) = make(order: Self.screenMac)
        m.overview(why: "test")
        let tip = HelpText.permission(.screen)

        func render(_ name: String, forced: Bool) throws -> NSBitmapImageRep {
            var view: AnyView = AnyView(PermissionGuide.rootView(model: m, close: {}).background(Plate.backdrop.color).environment(\.colorScheme, .dark))
            if forced { view = AnyView(view.environment(\.helpTipForced, tip.id)) }
            let r = ImageRenderer(content: view)
            r.scale = 2
            let rep = NSBitmapImageRep(cgImage: try XCTUnwrap(r.cgImage))
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("\(name).png"))
            return rep
        }
        func count(_ rep: NSBitmapImageRep, _ hit: (CGFloat, CGFloat, CGFloat) -> Bool) -> Int {
            var n = 0
            for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if hit(c.redComponent, c.greenComponent, c.blueComponent) { n += 1 }
            } }
            return n
        }
        let amber: (CGFloat, CGFloat, CGFloat) -> Bool = { r, g, b in r > 0.6 && g > 0.35 && g < r * 0.9 && b < g * 0.5 }
        let greenish: (CGFloat, CGFloat, CGFloat) -> Bool = { r, g, b in g > 0.6 && r < g * 0.5 }

        let bare = try render("perms-tip-green-without-card", forced: false)
        let card = try render("perms-tip-green", forced: true)
        let bareAmber = count(bare, amber), cardAmber = count(card, amber)
        let bareGreen = count(bare, greenish), cardGreen = count(card, greenish)
        print("PERMS-TIP amber without card \(bareAmber), with card \(cardAmber); green without card \(bareGreen), with card \(cardGreen)")
        XCTAssertGreaterThan(cardGreen, bareGreen, "the card is on screen and drawn in the picked green")
        XCTAssertEqual(cardAmber, bareAmber, "the card adds no amber")
    }
}
