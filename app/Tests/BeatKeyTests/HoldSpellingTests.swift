import XCTest
@testable import BeatKey

/// Hold (a button, never automatic), and how the scale and the MIDI key signature spell a key.
final class HoldSpellingTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func reading(_ key: String = "Ebm", _ pct: Int = 85, locked: Bool = true) -> Result {
        Result(file: LiveSession.songFile(1), name: "LIVE", bpm: "128.0",
               keys: [(key, pct), ("F#", 8), ("Bbm", 4)], bpmExact: 128.02, keyLocked: locked)
    }

    // MARK: hold

    func testHoldFreezesTheShownReadingAndReleaseJumpsToTheLiveOne() {
        var s = LiveSession()
        s.begin(why: "test")
        s.feed(.reading(reading("Ebm")))
        XCTAssertTrue(s.setHold(true))
        XCTAssertTrue(s.isHeld)
        s.feed(.reading(reading("Am", 90)))
        s.feed(.reading(reading("Am", 90)))       // listening goes on underneath
        XCTAssertEqual(s.state, .reading(reading("Ebm", locked: false)))      // still the frozen one
        XCTAssertEqual(s.current, .reading(reading("Am", 90, locked: false)))  // listening carried on
        XCTAssertTrue(s.setHold(false))
        XCTAssertFalse(s.isHeld)
        XCTAssertEqual(s.state, .reading(reading("Am", 90, locked: false)))    // straight to the current reading
    }

    func testHoldIsNeverAutomaticAndNeedsAReading() {
        var s = LiveSession()
        XCTAssertFalse(s.setHold(true))                        // not listening
        s.begin(why: "test")
        XCTAssertFalse(s.setHold(true))                        // nothing to hold yet
        XCTAssertFalse(s.isHeld)
        for _ in 0..<5 { s.feed(.reading(reading())) }
        XCTAssertFalse(s.isHeld)                               // a green lock never holds by itself
        XCTAssertTrue(s.toggleHold())
        XCTAssertTrue(s.isHeld)
        XCTAssertTrue(s.toggleHold())                          // a second press releases
        XCTAssertFalse(s.isHeld)
    }

    func testHoldStaysThroughSilenceANewSongStopAndFailure() {
        var s = LiveSession()
        s.begin(why: "test")
        s.feed(.reading(reading()))
        s.setHold(true)
        s.feed(.reset)
        XCTAssertTrue(s.isHeld)
        XCTAssertEqual(s.state, .reading(reading(locked: false)))
        XCTAssertEqual(s.current, .listening)
        XCTAssertNil(s.heldNote())

        s.feed(.reading(reading("Am", 90)))
        XCTAssertEqual(s.state, .reading(reading(locked: false)))
        XCTAssertEqual(s.heldNote(), "HELD · NOW HEARING Am")

        s.end(why: "test")
        XCTAssertEqual(s.state, .held(reading(locked: false)))
        XCTAssertEqual(s.state.result, reading(locked: false))
        XCTAssertFalse(s.state.isActive)

        s.begin(why: "test")
        XCTAssertEqual(s.state, .reading(reading(locked: false)))
        s.fail("x")
        XCTAssertEqual(s.state, .held(reading(locked: false)))
        XCTAssertEqual(s.heldNote(), "x")

        s.setHold(false)
        XCTAssertEqual(s.state, .failed("x"))
    }

    func testNewSongReleasesHold() {
        var s = LiveSession()
        s.begin(why: "test")
        s.feed(.reading(reading()))
        s.setHold(true)
        s.begin(why: "new song", releasingHold: true)
        XCTAssertFalse(s.isHeld)
        XCTAssertEqual(s.state, .listening)
    }

    func testHeldCaptionAndReadout() {
        let r = reading()
        XCTAssertEqual(LiveState.reading(r).status(source: "x", held: true), "HELD · LOCKED 85%")
        XCTAssertEqual(LiveState.reading(r).status(source: "x"), "LOCKED 85%")
        XCTAssertEqual(LiveState.listening.status(source: "Mic", held: true), "LISTENING · MIC")   // nothing held
        let m = MenuBarReadout.of(r, held: true)
        XCTAssertEqual(m.text, "⏸ Ebm 128.0")
        XCTAssertTrue(m.detail.hasPrefix("Held · "))
        XCTAssertEqual(MenuBarReadout.of(r).text, "Ebm 128.0")
    }

    func testControllerHoldOnlyWhileListeningWithAReading() {
        let c = LiveController(settings: LiveSettings(defaults: UserDefaults(suiteName: TestPrefs.name("hold-"))!),
                               launch: { _, _, _ in nil }, makeCapture: { _ in nil })
        XCTAssertFalse(c.toggleHold())
        XCTAssertFalse(c.isHeld)
    }

    // MARK: spelling (Scale and the MIDI key signature follow the key's own name)

    func testScaleSpellingFollowsTheKeyName() {
        XCTAssertEqual(Scale.of("Ebm")!.spelled, ["E♭", "F", "G♭", "A♭", "B♭", "C♭", "D♭"])
        XCTAssertEqual(Scale.of("D#m")!.spelled, ["D♯", "E♯", "F♯", "G♯", "A♯", "B", "C♯"])
        XCTAssertEqual(Scale.of("Gb")!.spelled, ["G♭", "A♭", "B♭", "C♭", "D♭", "E♭", "F"])
        XCTAssertEqual(Scale.of("F#")!.spelled, ["F♯", "G♯", "A♯", "B", "C♯", "D♯", "E♯"])
        XCTAssertEqual(Scale.of("Db")!.spelled, ["D♭", "E♭", "F", "G♭", "A♭", "B♭", "C"])
        XCTAssertEqual(Scale.of("C#")!.spelled, ["C♯", "D♯", "E♯", "F♯", "G♯", "A♯", "B♯"])
        XCTAssertEqual(Scale.of("Bbm")!.spelled, ["B♭", "C", "D♭", "E♭", "F", "G♭", "A♭"])
        XCTAssertEqual(Scale.of("A#m")!.spelled, ["A♯", "B♯", "C♯", "D♯", "E♯", "F♯", "G♯"])
        XCTAssertEqual(Scale.of("Ab")!.spelled, ["A♭", "B♭", "C", "D♭", "E♭", "F", "G"])
        XCTAssertEqual(Scale.of("G#")!.spelled, ["G♯", "A♯", "B♯", "C♯", "D♯", "E♯", "F♯♯"])   // 8 sharps, as written
        XCTAssertEqual(Scale.of("G#m")!.spelled, ["G♯", "A♯", "B", "C♯", "D♯", "E", "F♯"])
        XCTAssertEqual(Scale.of("Abm")!.spelled.first, "A♭")
        XCTAssertEqual(Scale.of("C")!.spelled, ["C", "D", "E", "F", "G", "A", "B"])
        XCTAssertEqual(Scale.of("Am")!.spelled, ["A", "B", "C", "D", "E", "F", "G"])
        XCTAssertEqual(Scale.of("Ebm")!.tonicName, "E♭")
        XCTAssertEqual(Scale.of("D#m")!.tonicName, "D♯")
        XCTAssertTrue(Scale.of("D#m")!.sharps)
        XCTAssertFalse(Scale.of("Ebm")!.sharps)
        XCTAssertEqual(Scale.of("D#m")!.notes, Scale.of("Ebm")!.notes)   // same notes on the keyboard
    }

    func testMidiKeySignatureFollowsTheSpelling() {
        func sig(_ k: String) -> Int? { MidiExport.keySignature(k)?.sharps }
        XCTAssertEqual(sig("Ebm"), -6)
        XCTAssertEqual(sig("D#m"), 6)
        XCTAssertEqual(sig("Bbm"), -5)
        XCTAssertEqual(sig("A#m"), 7)
        XCTAssertEqual(sig("Gb"), -6)
        XCTAssertEqual(sig("F#"), 6)
        XCTAssertEqual(sig("Db"), -5)
        XCTAssertEqual(sig("C#"), 7)
        XCTAssertEqual(sig("Ab"), -4)
        XCTAssertEqual(sig("G#"), -4)   // no 8-sharp signature: written as its equal, A-flat major
        XCTAssertEqual(sig("D#"), -3)
        XCTAssertEqual(sig("A#"), -2)
        XCTAssertEqual(MidiExport.keySignature("G#")?.minor, false)
    }

    func testHoldHotkeyDefaultsAppended() {
        XCTAssertEqual(HotkeyAction.hold.defaultShortcut!.display, "⌃⌥⌘H")
        XCTAssertEqual(HotkeyAction.hold.hotKeyID, 4)
    }
}
