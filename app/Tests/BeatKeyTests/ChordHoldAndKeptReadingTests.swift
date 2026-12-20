import AppKit
import SwiftUI
import XCTest
@testable import BeatKey

final class ChordHoldAndKeptReadingTests: XCTestCase {
    var lines: [String] = []
    override func setUp() { super.setUp(); lines = []; AppLog.sink = { [weak self] l in self?.lines.append(l) } }
    override func tearDown() { AppLog.sink = nil; super.tearDown() }

    func reading(_ key: String = "Cm", _ pct: Int = 80, bpm: String? = "105.0", song: Int = 1) -> Result {
        Result(file: LiveSession.songFile(song), name: "LIVE", bpm: bpm,
               keys: [(key, pct), ("Eb", 12), ("Gm", 6)], bpmExact: bpm == nil ? nil : 105.02, keyLocked: false)
    }
    func defaults() -> UserDefaults {
        let name = TestPrefs.name("beatkey-tests-")
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }
    func controller() -> (LiveController, LiveTests.FakePipe, LiveTests.FakeCapture) {
        let pipe = LiveTests.FakePipe(), cap = LiveTests.FakeCapture()
        let c = LiveController(settings: LiveSettings(defaults: defaults(), systemAvailable: false),
                               launch: { _, _, _ in pipe }, makeCapture: { _ in cap })
        return (c, pipe, cap)
    }
    func shown(_ c: LiveController, _ engine: ViewState = .idle) -> (result: Result, source: ShownSource)? {
        PocketState.shownReading(engine, live: c.state, page: Pager(), choice: nil, ruling: nil)
    }

    func testStoppingListenKeepsTheLastReadingShownAndSendable() throws {
        let (c, _, _) = controller()
        c.start()
        c.handle(.reading(reading()), gen: nil)
        XCTAssertNotNil(shown(c))
        c.stop()
        XCTAssertFalse(c.state.isActive)
        let kept = try XCTUnwrap(shown(c), "Listen stopped and threw the reading away")
        XCTAssertEqual(kept.result.keyInUse?.name, "Cm")
        XCTAssertEqual(kept.source, .listen)
        XCTAssertEqual(PocketState.shown(.idle, live: c.state, page: Pager())?.keyInUse?.name, "Cm")
        XCTAssertNotNil(Faceplate.liveReadout(c.state, source: "x", factor: .one), "the LCD went back to idle")
        XCTAssertTrue(lines.contains { $0.contains("off, kept Cm 80%") }, lines.joined(separator: "\n"))
    }

    func testListenOnIsListensReadingOrNothing() {
        let (c, _, _) = controller()
        c.start()
        c.handle(.reading(reading()), gen: nil)
        c.stop()
        c.start()
        XCTAssertEqual(c.state, .listening)
        let file = Result(file: URL(fileURLWithPath: "/x/a.wav"), name: "a.wav", bpm: "90", keys: [("Am", 70)], bpmExact: 90)
        XCTAssertNil(shown(c, .done(file)), "Listen is on with no reading yet: nothing, not the old reading and not a file")
        c.stop()
        XCTAssertNil(c.state.result, "Listen heard nothing this time: nothing to keep")
    }

    func testANewReadingAFileAndNewSongReplaceTheKeptOne() throws {
        let (c, _, _) = controller()
        c.start()
        c.handle(.reading(reading()), gen: nil)
        c.stop()
        c.start()
        c.handle(.reading(reading("Am", 90, song: 2)), gen: nil)
        XCTAssertEqual(shown(c)?.result.keyInUse?.name, "Am")
        c.stop()
        XCTAssertEqual(shown(c)?.result.keyInUse?.name, "Am", "the newest reading is the one kept")
        c.giveWay(to: "a download")
        XCTAssertNil(c.state.result, "a file took the LCD: the kept reading goes")
        let file = Result(file: URL(fileURLWithPath: "/x/a.wav"), name: "a.wav", bpm: "90", keys: [("Dm", 70)], bpmExact: 90)
        XCTAssertEqual(shown(c, .done(file))?.source, .file)

        c.start()
        c.handle(.reading(reading()), gen: nil)
        c.stop()
        XCTAssertNotNil(c.state.result)
        XCTAssertTrue(c.reset())
        XCTAssertNil(c.state.result, "NEW SONG drops the kept reading")
        XCTAssertEqual(c.state, .off)
        XCTAssertFalse(c.reset(), "nothing left to start over")
        XCTAssertTrue(lines.contains { $0.contains("live: the kept reading is dropped") })
    }

    func testStoppedWhileHeldKeepsTheHeldReadingAfterRelease() {
        let (c, _, _) = controller()
        c.start()
        c.handle(.reading(reading()), gen: nil)
        XCTAssertTrue(c.setHold(true))
        c.handle(.reading(reading("Am", 90)), gen: nil)
        c.stop()
        XCTAssertEqual(c.state.result?.keyInUse?.name, "Cm")
        c.setHold(false)
        XCTAssertEqual(c.state.result?.keyInUse?.name, "Cm", "what J last saw stays after the hold is released")
    }

    func testBroadcastKeepsTheKeptReadingAsListenAndPostsNothingOnStop() {
        let wire = BroadcastTests.Wire()
        let bc = Broadcast(transport: wire.transport, now: Date.init, salt: "s")
        let r = reading()
        bc.feed(state: .idle, live: .reading(r), page: Pager(), factor: .one, choice: nil)
        bc.feed(state: .idle, live: .stopped(r), page: Pager(), factor: .one, choice: nil)
        XCTAssertEqual(wire.infos.count, 1, "stopping Listen posted again")
        XCTAssertEqual(wire.infos[0]["source"] as? String, "listen")
        XCTAssertEqual(wire.infos[0]["key"] as? String, "Cm")
        bc.feed(state: .idle, live: .off, page: Pager(), factor: .one, choice: nil)
        XCTAssertEqual(wire.infos.last?["source"] as? String, "none")
    }

    func testChordHoldFreezesWhilePointerIsOverAndFollowsOnLeave() {
        var h = ChordHold()
        XCTAssertEqual(h.shown("Cm"), "Cm")
        XCTAssertEqual(h.shown("Eb"), "Eb")
        h.enter(showing: "Cm")
        XCTAssertEqual(h.shown("Eb"), "Cm", "the reading flipped under the pointer and the chords moved")
        XCTAssertEqual(h.shown("Gm"), "Cm")
        h.enter(showing: "Gm")
        XCTAssertEqual(h.shown("Gm"), "Cm", "moving inside the chords must not refresh the frozen key")
        h.leave()
        XCTAssertEqual(h.shown("Gm"), "Gm")
        h.enter(showing: nil)
        XCTAssertNil(h.shown("Eb"))
        h.leave()
        XCTAssertFalse(h.isOver)
    }

    @MainActor
    func testChordsRenderTheFrozenKeyNotTheFlippedReading() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        Pocket.snapshot = true
        defer { Pocket.snapshot = false }
        func state(_ key: String) -> PocketState {
            var s = PocketState()
            s.readout = .result(reading(key), page: nil, download: false, options: ResultOptions())
            return s
        }
        func render<V: View>(_ v: V) throws -> CGImage {
            let r = ImageRenderer(content: v.frame(width: HarmonyPanel.width, height: 640).environment(\.colorScheme, .dark))
            r.scale = 2
            return try XCTUnwrap(r.cgImage)
        }
        func data(_ cg: CGImage) throws -> Data {
            try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
        }
        func pixels(_ cg: CGImage) throws -> [UInt8] {
            let rows = try XCTUnwrap(cg.cropping(to: CGRect(x: 0, y: 740, width: cg.width, height: 260)))
            var out = [UInt8](repeating: 0, count: rows.width * rows.height * 4)
            let ctx = try XCTUnwrap(CGContext(data: &out, width: rows.width, height: rows.height, bitsPerComponent: 8,
                                              bytesPerRow: rows.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            ctx.draw(rows, in: CGRect(x: 0, y: 0, width: rows.width, height: rows.height))
            return out
        }
        func distance(_ a: CGImage, _ b: CGImage) throws -> Double {
            let (x, y) = (try pixels(a), try pixels(b))
            return zip(x, y).reduce(0.0) { $0 + abs(Double($1.0) - Double($1.1)) } / Double(x.count)
        }
        var frozen = ChordHold()
        frozen.enter(showing: "Cm")
        let cmImage = try render(HarmonyPanel(state: state("Cm")))
        let ebImage = try render(HarmonyPanel(state: state("Eb")))
        let heldImage = try render(HarmonyPanel(state: state("Eb"), hold: frozen))
        let flipped = try distance(cmImage, ebImage)
        XCTAssertGreaterThan(flipped, 1.0, "Cm and Eb must draw different chords")
        XCTAssertLessThan(try distance(heldImage, cmImage), flipped / 10, "the held panel's chords are not the first reading's")
        XCTAssertGreaterThan(try distance(heldImage, ebImage), flipped / 2, "the held panel shows the flipped reading's chords")
        let (cm, eb, held) = (try data(cmImage), try data(ebImage), try data(heldImage))
        if let dir = ProcessInfo.processInfo.environment["BEATKEY_CHORDHOLD_SHOTS"] {
            let url = URL(fileURLWithPath: dir)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try cm.write(to: url.appendingPathComponent("chords-1-reading-Cm.png"))
            try eb.write(to: url.appendingPathComponent("chords-2-BEFORE-reading-flips-to-Eb-chords-move.png"))
            try held.write(to: url.appendingPathComponent("chords-3-AFTER-pointer-over-chords-stay-on-Cm.png"))
        }
    }

    @MainActor
    func testStoppedWindowKeepsTheKeyOnTheLCD() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        Pocket.snapshot = true
        defer { Pocket.snapshot = false }
        func window(_ live: LiveState) throws -> Data {
            var s = PocketState()
            s.source = "System Audio"
            s.daw = "Pro Tools"
            s.advanced = true
            s.readout = Faceplate.readout(.idle, live: live, liveSource: "System Audio", page: Pager(), factor: .one,
                                          lastAction: .download, note: nil, reference: 440, onCycleTempo: nil)
            let v = FaceplateFace(state: s, picked: [], url: .constant(""), fieldFocused: .constant(false),
                                  pickFocused: .constant(false)).environment(\.colorScheme, .dark)
            let r = ImageRenderer(content: v)
            r.scale = 2
            let cg = try XCTUnwrap(r.cgImage)
            return try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
        }
        let r = reading()
        let before = try window(.off)
        let after = try window(.stopped(r))
        XCTAssertNotEqual(before, after)
        if let dir = ProcessInfo.processInfo.environment["BEATKEY_CHORDHOLD_SHOTS"] {
            let url = URL(fileURLWithPath: dir)
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try before.write(to: url.appendingPathComponent("listen-stopped-BEFORE-reading-thrown-away.png"))
            try after.write(to: url.appendingPathComponent("listen-stopped-AFTER-last-reading-kept.png"))
        }
    }
}

final class ChordClipKeyTests: XCTestCase {
    func testADraggedChordCarriesTheHeldKeyNotTheFlippedReading() throws {
        func state(_ key: String) -> PocketState {
            var s = PocketState()
            s.readout = .result(Result(file: LiveSession.songFile(1), name: "LIVE", bpm: "105.0",
                                       keys: [(key, 80), ("Gm", 6)], bpmExact: 105.02), page: nil, download: false,
                                options: ResultOptions())
            return s
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("beatkey-chordkey-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        var asked: [String?] = []
        var actions = PocketActions()
        actions.chordFile = { chord, key in
            asked.append(key)
            return ChordClip.write(chord, voicing: .root, bars: 1, bpm: 105, key: key, in: dir)
        }
        var hold = ChordHold()
        hold.enter(showing: HarmonyPanel.chordKey(state("Cm"), hold: hold))
        let flipped = state("Eb")
        let held = HarmonyPanel.chordKey(flipped, hold: hold)
        XCTAssertEqual(held, "Cm")
        let chord = Harmony.diatonic("Cm", quality: .triad)[0]
        let url = try XCTUnwrap(ChordCell.dragFile(chord, key: held, actions: actions))
        XCTAssertEqual(asked, ["Cm"], "the drag did not ask for the held key")
        XCTAssertEqual(try Data(contentsOf: url), ChordClip.data(chord, voicing: .root, bars: 1, bpm: 105, key: "Cm"))
        XCTAssertNotEqual(try Data(contentsOf: url), ChordClip.data(chord, voicing: .root, bars: 1, bpm: 105, key: "Eb"))
        hold.leave()
        XCTAssertEqual(HarmonyPanel.chordKey(flipped, hold: hold), "Eb")
    }
}
