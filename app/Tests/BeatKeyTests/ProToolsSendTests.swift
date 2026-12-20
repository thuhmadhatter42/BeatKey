import XCTest
@testable import BeatKey

final class ProToolsSendTests: XCTestCase {
    private final class World {
        var mode: ProToolsTempoMode = .ruler
        var rulerTempo = 120.0
        var key = ProToolsKey(pc: 0, minor: false, name: "C major")
        var plans: [AXPlan] = []
        var result = AXResult()
        var sessionRan = false
        var tempoReadFails = false

        func send() -> ProToolsSend {
            ProToolsSend(
                session: { body in self.sessionRan = true; return try body() },
                tempoMode: { self.mode },
                rulerTempo: {
                    if self.tempoReadFails { throw DAWError("Pro Tools gave no sample rate.") }
                    return self.rulerTempo
                },
                runAX: { plan in self.plans.append(plan); return self.result },
                readKey: { self.key })
        }
    }

    func testSentOnlyWhenProToolsReadsBackTheTempoAndKey() throws {
        let w = World()
        w.result = AXResult(tempoSet: true, keySet: true)
        w.rulerTempo = 99.7092
        w.key = ProToolsKey(pc: 3, minor: false, name: "Eb major")
        let s = try w.send().send(SendPayload(bpm: 99.71, key: "Eb"))
        XCTAssertEqual(s, "Set in Pro Tools and read back: tempo 99.71, key Eb major.")
        XCTAssertTrue(w.sessionRan)
        XCTAssertEqual(w.plans.count, 1)
        XCTAssertFalse(w.plans[0].tempo.isEmpty); XCTAssertFalse(w.plans[0].key.isEmpty)
    }

    func testKeyTheDialogSaidItTookButProToolsShowsAnotherIsAnError() {
        let w = World()
        w.result = AXResult(tempoSet: true, keySet: true)
        w.rulerTempo = 100
        w.key = ProToolsKey(pc: 0, minor: false, name: "C major")
        XCTAssertThrowsError(try w.send().send(SendPayload(bpm: 100, key: "Eb"))) { e in
            let f = e as? ProToolsSendFailed
            XCTAssertEqual(f?.lcd, "PRO TOOLS: KEY NOT SET")
            XCTAssertEqual(f?.description, "Pro Tools: tempo 100.00; key NOT set (Pro Tools reads C major).")
        }
    }

    func testTempoThatDoesNotReadBackIsAnError() {
        let w = World()
        w.result = AXResult(tempoSet: true, keySet: true)
        w.rulerTempo = 120
        w.key = ProToolsKey(pc: 3, minor: false, name: "Eb major")
        XCTAssertThrowsError(try w.send().send(SendPayload(bpm: 100, key: "Eb"))) { e in
            XCTAssertEqual((e as? ProToolsSendFailed)?.lcd, "PRO TOOLS: TEMPO NOT SET")
            XCTAssertTrue("\(e)".contains("Pro Tools reads 120.00, not 100.00"), "\(e)")
        }
        w.tempoReadFails = true
        XCTAssertThrowsError(try w.send().send(SendPayload(bpm: 100, key: "Eb"))) { e in
            XCTAssertTrue("\(e)".contains("could not read the tempo back"), "\(e)")
        }
    }

    func testRouteFailuresAreReportedAndNothingReadsAsSent() {
        let w = World()
        w.result = AXResult(tempoError: "no button \"Add Tempo Change\"", keyError: "item \"Eb major\" did not show as chosen")
        XCTAssertThrowsError(try w.send().send(SendPayload(bpm: 100, key: "Eb"))) { e in
            XCTAssertEqual((e as? ProToolsSendFailed)?.lcd, "PRO TOOLS: TEMPO AND KEY NOT SET")
            XCTAssertTrue("\(e)".contains("did not show as chosen"), "\(e)")
        }
    }

    func testManualTempoSessionIsRefusedNotFaked() {
        let w = World()
        w.mode = .manual(90)
        w.result = AXResult(keySet: true)
        w.key = ProToolsKey(pc: 3, minor: false, name: "Eb major")
        XCTAssertThrowsError(try w.send().send(SendPayload(bpm: 100, key: "Eb"))) { e in
            XCTAssertTrue("\(e)".contains("Manual Tempo"), "\(e)")
        }
        XCTAssertTrue(w.plans.first?.tempo.isEmpty ?? false, "no Tempo ruler event in a session that ignores the ruler")
    }

    func testOlderProToolsWithoutTheModeCommandUsesTheRuler() throws {
        let w = World()
        w.mode = .unknown("Pro Tools refused getSessionTempoMode")
        w.result = AXResult(tempoSet: true)
        w.rulerTempo = 140
        XCTAssertEqual(try w.send().send(SendPayload(bpm: 140, key: nil)), "Set in Pro Tools and read back: tempo 140.00.")
    }

    func testKeyOnlyLeavesTempoAlone() throws {
        let w = World()
        w.result = AXResult(keySet: true)
        w.key = ProToolsKey(pc: 2, minor: false, name: "D major")
        XCTAssertEqual(try w.send().send(SendPayload(bpm: nil, key: "D")),
                       "Set in Pro Tools and read back: key D major. No BPM yet; tempo left alone.")
        XCTAssertTrue(w.plans[0].tempo.isEmpty)
    }

    func testKeyNamesAsProToolsShowsThem() {
        XCTAssertEqual(ProToolsKey.parse("Selected. Eb major"), ProToolsKey(pc: 3, minor: false, name: "Eb major"))
        XCTAssertEqual(ProToolsKey.parse("F# minor"), ProToolsKey(pc: 6, minor: true, name: "F# minor"))
        XCTAssertNil(ProToolsKey.parse("Selected."))
        XCTAssertNil(ProToolsKey.parse("H major"))
    }

    func testSampleRateNamesOldAndNew() {
        XCTAssertEqual(ProToolsDriver.parseRate("SRate_48000"), 48000)
        XCTAssertEqual(ProToolsDriver.parseRate("SR_44100"), 44100)
        XCTAssertNil(ProToolsDriver.parseRate("SRate_None"))
        XCTAssertNil(ProToolsDriver.parseRate("48000"))
    }
}

final class SendNoticeTests: XCTestCase {
    private let r = Result(file: URL(fileURLWithPath: "/x/Beat.wav"), name: "Beat.wav", bpm: "100.00", keys: [("Eb", 80)], bpmExact: 100)

    func testOutcomeLines() {
        XCTAssertEqual(SendNotice.sent([SendOutcome(daw: .proTools, ok: true, message: "")]),
                       SendNotice.Line(text: "SENT TO PRO TOOLS ✓", failed: false))
        XCTAssertEqual(SendNotice.sent([SendOutcome(daw: .proTools, ok: false, message: "x", lcd: "PRO TOOLS: KEY NOT SET")]),
                       SendNotice.Line(text: "PRO TOOLS: KEY NOT SET", failed: true))
        XCTAssertEqual(SendNotice.sent([SendOutcome(daw: .logic, ok: false, message: "x")]),
                       SendNotice.Line(text: "LOGIC PRO DID NOT TAKE IT", failed: true))
        XCTAssertEqual(SendNotice.sent([SendOutcome(daw: .logic, ok: true, message: ""), SendOutcome(daw: .ableton, ok: false, message: "")]),
                       SendNotice.Line(text: "SENT TO 1 OF 2 DAWS", failed: true))
    }

    func testNoticeTakesTheLCDsStatusLine() {
        let fail = SendNotice.Line(text: "PRO TOOLS: KEY NOT SET", failed: true)
        guard case .result(_, _, _, let note, let o) = Faceplate.noticed(.result(r, page: nil, download: false), fail) else { return XCTFail() }
        XCTAssertEqual(note, "PRO TOOLS: KEY NOT SET"); XCTAssertTrue(o.noteFailed)
        guard case .listening(let status) = Faceplate.noticed(.listening(status: "LISTENING"), SendNotice.Line(text: SendNotice.noReading, failed: true)) else { return XCTFail() }
        XCTAssertEqual(status, SendNotice.noReading)
        guard case .error(let m, _, let hint) = Faceplate.noticed(.idle, SendNotice.Line(text: SendNotice.noReading, failed: true)) else { return XCTFail() }
        XCTAssertEqual(m, SendNotice.noReading); XCTAssertEqual(hint, SendNotice.idleHint)
        guard case .working = Faceplate.noticed(.working(stage: "x", download: false), fail) else { return XCTFail("a running job keeps its LCD") }
        guard case .result(_, _, _, nil, _) = Faceplate.noticed(.result(r, page: nil, download: false), nil) else { return XCTFail() }
    }

    func testSendWithNoReadingIsRefusedOnTheLCD() {
        let empty = Result(file: URL(fileURLWithPath: "/x/Live"), name: "LIVE", bpm: nil, keys: [])
        DAWSendController.send(empty, toAll: false)
        XCTAssertEqual(SendNotice.shared.line, SendNotice.Line(text: SendNotice.noReading, failed: true))
        DAWSendController.refuse("no reading on show", lcd: SendNotice.noReading)
        XCTAssertEqual(SendNotice.shared.line?.text, "NO READING YET · NOTHING SENT")
    }
}
