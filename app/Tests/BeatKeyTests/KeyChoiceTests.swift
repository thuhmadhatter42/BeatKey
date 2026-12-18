import XCTest
@testable import BeatKey

final class KeyChoiceTests: XCTestCase {
    let r = Result(file: URL(fileURLWithPath: "/tmp/beat.mp3"), name: "beat", bpm: "140",
                   keys: [("Fm", 60), ("Ab", 25), ("Cm", 10)])

    func testChosenKeyPinsAndNeverMovesOrWeighs() {
        let c = KeyChoice(file: r.file, name: r.name, pitchClass: 8, minor: false, slot: 1)
        let s = r.respelled(choice: c)
        XCTAssertEqual(s.keys.map { $0.0 }, ["Fm", "Ab", "Cm"])      // the detector's order
        XCTAssertEqual(s.keys.map { $0.1 }, [60, 25, 10])            // and its percentages
        XCTAssertEqual(s.keyInUse?.name, "Ab")                       // the pick is the key in use
    }

    func testChoiceForAnotherReadingIsIgnored() {
        let c = KeyChoice(file: URL(fileURLWithPath: "/tmp/other.mp3"), name: "other", pitchClass: 8, minor: false)
        XCTAssertEqual(r.respelled(choice: c).keyInUse?.name, "Fm")
    }

    func testChoiceOutsideTopThreeTakesNoSlotAndIsStillTheKeyInUse() {
        let c = KeyChoice(file: r.file, name: r.name, pitchClass: 2, minor: false)
        let s = r.respelled(choice: c)
        XCTAssertEqual(s.keys.map { $0.0 }, ["Fm", "Ab", "Cm"])      // slots keep showing the detector
        XCTAssertEqual(s.keyInUse?.name, "D")
        XCTAssertEqual(s.keyInUse?.percent, 0)
    }

    func testAllKeysAreSpelledLikeAutoTune() {
        XCTAssertEqual(KeyChoice.allKeys.count, 24)
        XCTAssertEqual(Array(KeyChoice.allKeys.prefix(12)), ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"])
        XCTAssertEqual(Array(KeyChoice.allKeys.suffix(12)),
                       ["Cm", "C#m", "Dm", "Ebm", "Em", "Fm", "F#m", "Gm", "G#m", "Am", "Bbm", "Bm"])
        for (i, k) in KeyChoice.allKeys.enumerated() {
            let kc = KeyNames.parse(k)
            XCTAssertEqual(kc?.pitchClass, i % 12, k)
            XCTAssertEqual(kc?.minor, i >= 12, k)
        }
    }

    /// The 24 names every readout shows, pinned before click-to-respell was taken out (2026-11-10)
    /// and held after: whichever way the analyzer (or an old saved reading) spells a key, the
    /// dial / top 3, the menu-bar item, the window's readout, the key a send acts on and the key
    /// wheel all show Auto-Tune's name.
    func testDisplayedNamesForAll24KeysArePinned() {
        let shown = ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B",
                     "Cm", "C#m", "Dm", "Ebm", "Em", "Fm", "F#m", "Gm", "G#m", "Am", "Bbm", "Bm"]
        let sharp = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
        let flat = ["C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B"]
        XCTAssertEqual(KeyChoice.allKeys, shown)
        var p = Pager()
        p.reset(count: 1)
        for i in 0..<24 {
            let pc = i % 12, minor = i >= 12, m = minor ? "m" : ""
            let want = shown[i]
            XCTAssertEqual(KeyWheel(keys: []).name(pc, minor: minor), want, "wheel \(want)")
            for given in [sharp[pc] + m, flat[pc] + m] {
                let read = Result(file: URL(fileURLWithPath: "/tmp/\(given).wav"), name: "\(given).wav", bpm: "120",
                                  keys: [(given, 80), ("C", 10)], bpmExact: 120)
                XCTAssertEqual(MenuBarReadout.of(read, choice: nil).text, "\(want) 120.0", given)
                XCTAssertEqual(PocketState.shown(.done(read), live: .off, page: p)?.keys.first?.0, want, given)
                guard case .result(let r, _, _, _, _) = Faceplate.readout(
                    .done(read), live: .off, liveSource: "", page: p, factor: .one, lastAction: .download,
                    note: nil, reference: 440, onCycleTempo: nil) else { return XCTFail(given) }
                XCTAssertEqual(r.keys.first?.0, want, given)
                guard case .result(let l, _, _, _, _)? = Faceplate.liveReadout(.reading(read), source: "x", factor: .one)
                else { return XCTFail(given) }
                XCTAssertEqual(l.keys.first?.0, want, given)
                XCTAssertEqual(KeyWheel(keys: r.keys).name(pc, minor: minor), want, "wheel from \(given)")
            }
        }
    }

    func testChooseRecordsTheReading() {
        let s = SpellingSettings()
        s.setManualKey("G#", of: r, from: .topKeys)
        XCTAssertEqual(s.manualKey, KeyChoice(file: r.file, name: r.name, pitchClass: 8, minor: false, slot: 1))
    }

    /// The one key table feeds every surface: the pocket keyboard's black keys, the key signature
    /// (a spelling no staff has reads as the key it equals) and the parser.
    func testOneTableFeedsNamesSignaturesAndTheParser() {
        XCTAssertEqual((0..<12).map { KeyNames.pitchName($0, sharps: true) },
                       ["C", "C♯", "D", "D♯", "E", "F", "F♯", "G", "G♯", "A", "A♯", "B"])
        XCTAssertEqual((0..<12).map { KeyNames.pitchName($0, sharps: false) },
                       ["C", "D♭", "D", "E♭", "E", "F", "G♭", "G", "A♭", "A", "B♭", "B"])
        XCTAssertEqual(KeyNames.parse("G#")?.sharps, 8)                  // the spelling's own signature
        XCTAssertEqual(MidiExport.keySignature("G#")?.sharps, -4)        // the staff's: Ab
        XCTAssertEqual(MidiExport.keySignature("D#")?.sharps, -3)
        XCTAssertEqual(MidiExport.keySignature("Fb")?.sharps, 4)
        XCTAssertEqual(KeyNames.parse("Ebm")?.pitchClass, 3)
        XCTAssertEqual(KeyNames.parse("Ebm")?.minor, true)
        XCTAssertNil(KeyNames.parse("H"))
        XCTAssertNil(KeyNames.parse("Cmaj"))
        for pc in 0..<12 {
            for minor in [false, true] {
                let name = KeyChoice.keyName(pc, minor: minor)
                XCTAssertEqual(KeyNames.parse(name)?.pitchClass, pc, name)
                XCTAssertEqual(KeyNames.parse(name)?.minor, minor, name)
            }
        }
    }
}
