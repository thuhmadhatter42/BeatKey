import XCTest
@testable import BeatKey

/// A mid-listen input drop or format change is not an error (J, 2026-11-15: "no music playing, and
/// yet the UI visually communicates a catastrophic error"): Listen stays on, the capture restarts
/// on the device, and when the device is gone for good Listen fails with the error (never another source:
/// J 2026-12-06, rigid bring-up).
final class InputDropTests: XCTestCase {
    typealias FakePipe = LiveTests.FakePipe
    typealias FakeCapture = LiveTests.FakeCapture

    private func defaults() -> UserDefaults {
        let name = TestPrefs.name("beatkey-tests-")
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    private func mainHop() {
        let exp = expectation(description: "main hop")
        DispatchQueue.main.async { exp.fulfill() }
        wait(for: [exp], timeout: 1)
    }

    // MARK: the permission prompt answered after Listen was stopped

    /// First-ever Listen: the prompt is up, the user stops Listen, then clicks Allow. The mic must not start
    /// (it used to, and the orange dot stayed on until quit).
    func testAllowAfterStopNeverStartsTheMic() {
        var lines: [String] = []
        AppLog.sink = { lines.append($0) }
        defer { AppLog.sink = nil }
        let c = InputCapture(deviceUID: nil, channel: 0)
        var samples = 0, errors: [String] = []
        let asked = c.attempt          // the start() whose prompt is up
        c.stop()
        c.accessAnswered(true, attempt: asked, onSamples: { _ in samples += 1 }, onError: { errors.append($0) })
        XCTAssertFalse(c.isRunning)
        XCTAssertEqual(samples, 0)
        XCTAssertEqual(errors, [])
        XCTAssertTrue(lines.contains { $0.contains("after Listen was stopped") }, lines.joined(separator: "\n"))
    }

    // MARK: the pure decisions

    func testRecoveryRestartsRetriesOnceThenGivesUp() {
        XCTAssertEqual(InputRecovery.next(attempt: 1, ok: true), .restarted)
        XCTAssertEqual(InputRecovery.next(attempt: 1, ok: false), .retry(after: 1))
        XCTAssertEqual(InputRecovery.next(attempt: 2, ok: true), .restarted)
        XCTAssertEqual(InputRecovery.next(attempt: 2, ok: false), .giveUp, "bounded: never an open-ended loop")
        XCTAssertEqual(InputRecovery.next(attempt: 9, ok: false), .giveUp)
    }

    func testRecoveryRestartsOnlyWhenStoppedOrTheFormatChanged() {
        XCTAssertTrue(InputRecovery.needsRestart(engineRunning: false, tapRate: 44100, tapChannels: 2, nowRate: 44100, nowChannels: 2))
        XCTAssertTrue(InputRecovery.needsRestart(engineRunning: true, tapRate: 44100, tapChannels: 2, nowRate: 48000, nowChannels: 2))
        XCTAssertTrue(InputRecovery.needsRestart(engineRunning: true, tapRate: 44100, tapChannels: 2, nowRate: 44100, nowChannels: 8))
        XCTAssertFalse(InputRecovery.needsRestart(engineRunning: true, tapRate: 44100, tapChannels: 2, nowRate: 44100, nowChannels: 2),
                       "our own restart must not set off another")
    }

    // MARK: the controller

    private struct Rig {
        let c: LiveController
        let settings: LiveSettings
        var pipe: FakePipe
        let asked: Box
        final class Box { var sources: [LiveSource] = []; var caps: [FakeCapture] = [] }
    }

    private func rig(saved: LiveSource, systemAvailable: Bool = true, systemCapture: Bool = true) -> Rig {
        let s = LiveSettings(defaults: defaults(), systemAvailable: systemAvailable)
        s.source = saved
        let pipe = FakePipe(), box = Rig.Box()
        let c = LiveController(settings: s, launch: { _, _, _ in pipe },
                               makeCapture: { src in
                                   box.sources.append(src)
                                   if src == .system && !systemCapture { return nil }
                                   let k = FakeCapture(); box.caps.append(k); return k
                               },
                               devices: { [InputDevice(id: 7, uid: "interface", name: "Interface", channels: 2)] })
        return Rig(c: c, settings: s, pipe: pipe, asked: box)
    }

    func testDropWaitingIsCalmNotAnError() {
        let r = rig(saved: .input(uid: "interface", channel: 0))
        r.c.start()
        let song = r.c.songChange.to
        r.asked.caps[0].onDrop?(.waiting)
        mainHop()
        XCTAssertEqual(r.c.state, .listening, "still listening: not FAILED")
        XCTAssertEqual(r.c.notice, "WAITING FOR MUSIC...")
        guard case .listening(let status)? = Faceplate.liveReadout(r.c.state, source: r.c.sourceName, factor: .one,
                                                                    notice: r.c.notice) else { return XCTFail("not the neutral listening readout") }
        XCTAssertEqual(status, "WAITING FOR MUSIC...")
        XCTAssertEqual(r.c.state.lamp, .listening)
        XCTAssertEqual(r.c.songChange.to, song)
        r.c.stop()
    }

    func testWaitingEndsWithTheFirstMusic() {
        let r = rig(saved: .input(uid: "interface", channel: 0))
        r.c.start()
        r.asked.caps[0].onDrop?(.waiting)
        mainHop()
        r.asked.caps[0].onSamples?([0, 0, 0])
        r.c.tickLevel()
        XCTAssertEqual(r.c.notice, "WAITING FOR MUSIC...", "silence is not music")
        r.asked.caps[0].onSamples?([0.4, -0.3, 0.2])
        r.c.tickLevel()
        XCTAssertNil(r.c.notice)
        XCTAssertEqual(r.c.state, .listening)
        r.c.stop()
    }

    func testGoneFailsWithTheErrorAndNeverOpensAnotherSource() {
        var lines: [String] = []
        AppLog.sink = { lines.append($0) }
        defer { AppLog.sink = nil }
        let saved = LiveSource.input(uid: "interface", channel: 0)
        let r = rig(saved: saved)
        r.c.start()
        let old = r.asked.caps[0]
        old.onDrop?(.gone(why: "NO AUDIO INPUT FOUND"))
        mainHop()
        XCTAssertEqual(r.asked.sources, [saved], "no Mac audio capture: never another source")
        XCTAssertTrue(old.stopped)
        XCTAssertEqual(r.c.state, .failed(InputCapture.lostText))
        XCTAssertTrue(r.pipe.closed)
        XCTAssertEqual(r.settings.source, saved, "the saved device choice is never overwritten")
        let gone = lines.filter { $0.contains("is gone") }
        XCTAssertEqual(gone.count, 1, lines.joined(separator: "\n"))
        XCTAssertTrue(gone[0].contains("Interface") && gone[0].contains("uid interface") && gone[0].contains("NO AUDIO INPUT FOUND"), gone[0])
    }

    func testGoneWithoutMacAudioFailsTheSameWay() {
        let r = rig(saved: .input(uid: "interface", channel: 0), systemAvailable: false)
        r.c.start()
        r.asked.caps[0].onDrop?(.gone(why: "NO AUDIO INPUT FOUND"))
        mainHop()
        XCTAssertEqual(r.c.state, .failed(InputCapture.lostText))
        XCTAssertTrue(r.pipe.closed)
    }

    func testADropFromAnOldListenIsIgnored() {
        let r = rig(saved: .input(uid: "interface", channel: 0))
        r.c.start()
        let first = r.asked.caps[0]
        r.c.start(why: "new song")
        first.onDrop?(.gone(why: "late"))
        first.onDrop?(.waiting)
        mainHop()
        XCTAssertEqual(r.c.state, .listening)
        XCTAssertNil(r.c.notice)
        XCTAssertEqual(r.asked.sources.count, 2, "no capture for a stale drop")
        r.c.stop()
    }

    func testDropWhenOffIsIgnored() {
        let r = rig(saved: .input(uid: "interface", channel: 0))
        r.c.start()
        let cap = r.asked.caps[0]
        r.c.stop()
        cap.onDrop?(.gone(why: "late"))
        mainHop()
        XCTAssertEqual(r.c.state, .off)
    }
}
