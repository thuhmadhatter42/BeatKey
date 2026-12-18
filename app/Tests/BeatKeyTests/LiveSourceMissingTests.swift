import XCTest
@testable import BeatKey

/// A saved source that is not there (an unplugged input, a closed app) is refused at bring-up: Listen stays
/// dark with the error on the LCD and one beatkey.log line naming it. Never a silent (or noticed) switch to
/// another source (J 2026-12-06, rigid bring-up; replaces the 2026-11-05 fallback to Mac audio).
final class LiveSourceMissingTests: XCTestCase {
    typealias FakePipe = LiveTests.FakePipe
    typealias FakeCapture = LiveTests.FakeCapture

    func defaults() -> UserDefaults {
        let name = TestPrefs.name("beatkey-tests-")
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    func testPlanMissingDeviceIsRefused() {
        let p = LiveSourcePlan.plan(saved: .input(uid: "scarlett", channel: 3), connectedUIDs: ["builtin"])
        XCTAssertEqual(p, .missing(LiveSourcePlan.inputMissingText))
        XCTAssertEqual(LiveSourcePlan.inputMissingText, "THAT INPUT IS NOT CONNECTED · PICK ANOTHER IN SETTINGS",
                       "the same sentence InputCapture uses for the same condition")
    }

    func testPlanPresentDeviceIsUsed() {
        let saved = LiveSource.input(uid: "scarlett", channel: 3)
        XCTAssertEqual(LiveSourcePlan.plan(saved: saved, connectedUIDs: ["scarlett", "builtin"]), .use(saved))
        // the default input and System Audio are never "missing"
        XCTAssertEqual(LiveSourcePlan.plan(saved: .input(uid: nil, channel: 0), connectedUIDs: []), .use(.input(uid: nil, channel: 0)))
        XCTAssertEqual(LiveSourcePlan.plan(saved: .system, connectedUIDs: []), .use(.system))
    }

    private func settings(_ source: LiveSource, systemAvailable: Bool = true) -> LiveSettings {
        let s = LiveSettings(defaults: defaults(), systemAvailable: systemAvailable)
        s.source = source
        return s
    }

    func testControllerMissingDeviceStaysDarkWithTheErrorAndOneLogLine() {
        var lines: [String] = []
        AppLog.sink = { lines.append($0) }
        defer { AppLog.sink = nil }
        let saved = LiveSource.input(uid: "scarlett", channel: 2)
        let s = settings(saved)
        var asked: [LiveSource] = [], launched = 0
        let c = LiveController(settings: s, launch: { _, _, _ in launched += 1; return FakePipe() },
                               makeCapture: { src in asked.append(src); return FakeCapture() },
                               devices: { [InputDevice(id: 1, uid: "builtin", name: "MacBook Pro Microphone", channels: 1)] })
        c.start()
        XCTAssertEqual(asked, [], "no capture of any other source")
        XCTAssertEqual(launched, 0, "no analyzer")
        XCTAssertEqual(c.state, .failed(LiveSourcePlan.inputMissingText))
        XCTAssertNil(c.notice)
        XCTAssertEqual(s.source, saved, "the saved device choice is never overwritten")
        guard case .error(let m, _, _)? = Faceplate.liveReadout(c.state, source: c.sourceName, factor: .one, notice: c.notice)
        else { return XCTFail("the LCD shows an error") }
        XCTAssertEqual(m, "THAT INPUT IS NOT CONNECTED · PICK ANOTHER IN SETTINGS")
        let missing = lines.filter { $0.contains("is not connected") }
        XCTAssertEqual(missing.count, 1, lines.joined(separator: "\n"))
        XCTAssertTrue(missing[0].contains("uid scarlett") && missing[0].contains("ch 2") && missing[0].contains("MacBook Pro Microphone [builtin]"),
                      missing[0])
        XCTAssertFalse(lines.contains { $0.contains("falling back") || $0.contains("System Audio)") }, lines.joined(separator: "\n"))
    }

    func testControllerMissingDeviceIsRefusedWithoutSystemAudioToo() {
        let c = LiveController(settings: settings(.input(uid: "scarlett", channel: 0), systemAvailable: false),
                               launch: { _, _, _ in FakePipe() }, makeCapture: { _ in FakeCapture() }, devices: { [] })
        c.start()
        XCTAssertEqual(c.state, .failed(LiveSourcePlan.inputMissingText))
    }

    func testControllerPresentDeviceOpensTheDevice() {
        let saved = LiveSource.input(uid: "scarlett", channel: 2)
        var asked: [LiveSource] = []
        let c = LiveController(settings: settings(saved), launch: { _, _, _ in FakePipe() },
                               makeCapture: { src in asked.append(src); return FakeCapture() },
                               devices: { [InputDevice(id: 7, uid: "scarlett", name: "Scarlett 4i4", channels: 4)] })
        c.start()
        XCTAssertEqual(asked, [saved])
        XCTAssertEqual(c.sourceName, "Scarlett 4i4 · Ch 2")
        XCTAssertNil(c.notice)
        c.stop()
    }

    func testPluggedBackInListensAgain() {
        let saved = LiveSource.input(uid: "scarlett", channel: 0)
        var plugged = false
        let c = LiveController(settings: settings(saved), launch: { _, _, _ in FakePipe() },
                               makeCapture: { _ in FakeCapture() },
                               devices: { plugged ? [InputDevice(id: 7, uid: "scarlett", name: "Scarlett 4i4", channels: 4)] : [] })
        c.start()
        XCTAssertEqual(c.state, .failed(LiveSourcePlan.inputMissingText))
        plugged = true
        c.start()
        XCTAssertEqual(c.state, .listening)
        c.stop()
    }
}
