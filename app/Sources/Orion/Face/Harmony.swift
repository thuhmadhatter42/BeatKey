import AppKit
import Foundation

// Advanced mode's music logic (docs/plans/orra-parity.md §2): the Camelot code, the chord strip
// (diatonic + borrowed chords, triads / 7ths / 9ths, four voicings), the MATCH TO transpose
// shift and the chord's MIDI clip. Pure, so it can be tested; the views are in HarmonyView.swift.

/// The DJ wheel's code: 1...12 round the circle of fifths, A = minor, B = major. C = 8B, Am = 8A.
enum Camelot {
    /// "8B" for C major, "5A" for C minor.
    static func code(pitchClass pc: Int, minor: Bool) -> String {
        // a minor key shares its relative major's number
        let majorPC = minor ? (pc + 3) % 12 : ((pc % 12) + 12) % 12
        let n = (majorPC * 7 % 12 + 7) % 12 + 1
        return "\(n)\(minor ? "A" : "B")"
    }

    /// The code for a key name as shown ("Ebm" → "2A"); nil = not a key name.
    static func code(_ key: String) -> String? {
        guard let k = KeyNames.parse(key) else { return nil }
        return code(pitchClass: k.pitchClass, minor: k.minor)
    }

    /// The relative key, spelled from the key's own letters: Ebm → "Gb", D#m → "F#", C → "Am".
    static func relative(_ key: String) -> String? {
        guard let s = Scale.of(key) else { return nil }
        // relative major = the minor scale's 3rd degree; relative minor = the major scale's 6th
        let degree = s.minor ? 2 : 5
        let pc = (s.tonic + (s.minor ? Scale.naturalMinor : Scale.major)[degree]) % 12
        let name = Scale.spell(pc, letter: s.tonicLetter + degree)
            .replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b")
        return name + (s.minor ? "" : "m")
    }
}

/// A key as the wheel holds it: pitch class 0...11 and major / minor.
struct WheelKey: Hashable {
    let pc: Int
    let minor: Bool
    init(_ pc: Int, minor: Bool) { self.pc = ((pc % 12) + 12) % 12; self.minor = minor }
}

/// The keys that fit a pick (J 2026-11-09, design pass): its two neighbours on the circle of
/// fifths (same ring, a fifth up and down: one note apart) and its relative (other ring, the same
/// seven notes). The key wheel outlines them faintly.
enum KeyFit {
    static func keys(_ k: WheelKey) -> Set<WheelKey> {
        let relative = k.minor ? WheelKey(k.pc + 3, minor: false) : WheelKey(k.pc + 9, minor: true)
        return [WheelKey(k.pc + 7, minor: k.minor), WheelKey(k.pc + 5, minor: k.minor), relative]
    }

    /// The fits for a key name as shown ("Cm"); empty = not a key name.
    static func keys(_ name: String) -> Set<WheelKey> {
        guard let c = KeyNames.parse(name) else { return [] }
        return keys(WheelKey(c.pitchClass, minor: c.minor))
    }
}


/// MATCH TO: how far to pitch the beat so its key lands on the project's key.
enum Transpose {
    /// Semitones (-5...+6) that move `from` onto `to`. A relative major / minor counts as a
    /// match: Cm onto Eb is 0. nil = a name that is not a key.
    static func shift(from: String, to: String) -> Int? {
        guard let a = KeyNames.parse(from), let b = KeyNames.parse(to) else { return nil }
        // compare in the target's mode: the detected key, or its relative
        var pc = a.pitchClass
        if a.minor != b.minor { pc = a.minor ? (pc + 3) % 12 : (pc + 9) % 12 }
        var s = ((b.pitchClass - pc) % 12 + 12) % 12
        if s > 6 { s -= 12 }
        return s
    }

    /// The key that `key` lands on when pitched `n` semitones (its own mode): the row's cell read the other way.
    static func target(from key: String, by n: Int) -> String? {
        guard let k = KeyNames.parse(key) else { return nil }
        return KeyNames.name(k.pitchClass + n, minor: k.minor)
    }

    /// The row's cells.
    static let range = -6...6

    /// Whether the row's cell `cell` is the shift (a tritone lights both ends, -6 and +6).
    static func lit(_ cell: Int, shift: Int?) -> Bool {
        guard let s = shift else { return false }
        return ((cell - s) % 12 + 12) % 12 == 0
    }

    /// "+3", "−2", "0".
    static func label(_ n: Int) -> String { n > 0 ? "+\(n)" : n < 0 ? "−\(-n)" : "0" }
}

/// A chord as a MIDI clip: the reading's tempo, the chord held for 1, 2 or 4 bars of 4/4.
enum ChordClip {
    static let barChoices = [1, 2, 4]
    /// A click plays the chord this long at most, so a 4-bar slow chord does not drone.
    static let maxHearSeconds = 6.0
    static let velocity: UInt8 = MidiExport.defaultVelocity

    static func ticks(bars: Int) -> UInt32 { UInt32(max(1, bars) * 4) * UInt32(MidiExport.ticksPerQuarter) }

    /// The tempo the clip and the click use: the BPM on show (with its ×2 / ×0.5), else 120.
    static func bpm(_ r: Result?, factor: TempoFactor) -> Double {
        if let r, let v = Tempo.text(r, factor: factor).flatMap(Double.init), (1...1000).contains(v) { return v }
        return 120
    }

    /// How long a click sounds: the clip's length at `bpm`, at most maxHearSeconds.
    static func hearSeconds(bars: Int, bpm: Double) -> Double {
        min(maxHearSeconds, Double(max(1, bars) * 4) * 60 / max(1, bpm))
    }

    /// The .mid bytes (MidiExport's one writer): tempo, 4/4, the key, the chord held `bars`.
    /// `bpm` nil = no tempo or meter event (the copy: Live asks "Import tempo and time signature
    /// data?" when an Arrangement paste carries one).
    static func data(_ chord: Chord, voicing: Voicing, bars: Int, bpm: Double?, key: String?) -> Data {
        MidiExport.data(bpm: bpm, key: key, trackName: chord.asciiName,
                        notes: chord.notes(voicing), noteTicks: ticks(bars: bars), velocity: velocity)
    }

    /// "Cm7 root 2 bars 140 BPM.mid" (ASCII: every DAW takes it).
    /// No BPM (the copy, which carries no tempo): "Cm7 root 2 bars.mid".
    static func fileName(_ chord: Chord, voicing: Voicing, bars: Int, bpm: Double?) -> String {
        let base = "\(chord.asciiName) \(voicing.rawValue) \(bars) bar\(bars == 1 ? "" : "s")"
        guard let bpm else { return base + ".mid" }
        let b = bpm == bpm.rounded() ? String(Int(bpm)) : String(format: "%.2f", bpm)
        return "\(base) \(b) BPM.mid"
    }

    /// Where dragged clips are written (the system temp folder; macOS clears it).
    static var directory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Beat Key Chords", isDirectory: true)
    }

    static func owns(_ url: URL) -> Bool {
        url.deletingLastPathComponent().resolvingSymlinksInPath().path == directory.resolvingSymlinksInPath().path
    }

    /// Writes the clip for a drag (or, with bpm nil, for the copy); nil (and a log line) when it
    /// could not be written.
    static func write(_ chord: Chord, voicing: Voicing, bars: Int, bpm: Double?, key: String?,
                      in dir: URL = ChordClip.directory) -> URL? {
        store(chord, voicing: voicing, bars: bars, bpm: bpm, key: key, in: dir)?.url
    }

    /// The one writer: builds the bytes once, writes them, and returns the file with the same bytes.
    private static func store(_ chord: Chord, voicing: Voicing, bars: Int, bpm: Double?, key: String?,
                              in dir: URL) -> (url: URL, bytes: Data)? {
        let url = dir.appendingPathComponent(fileName(chord, voicing: voicing, bars: bars, bpm: bpm))
        let bytes = data(chord, voicing: voicing, bars: bars, bpm: bpm, key: key)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try bytes.write(to: url, options: .atomic)
            return (url, bytes)
        } catch {
            AppLog.log("chord clip: could not write \(url.lastPathComponent): \(error.localizedDescription)")
            return nil
        }
    }

    /// Raw MIDI bytes: what Pro Tools' MIDI Editor pastes (it ignores a file URL).
    static let pasteboardMidiType = NSPasteboard.PasteboardType("public.midi-audio")

    /// ONE pasteboard item with the clip's file URL (Ableton Live pastes a .mid file into Session
    /// slots and the Arrangement) and the same bytes as public.midi-audio (Pro Tools' MIDI Editor).
    @discardableResult
    static func put(_ bytes: Data, file url: URL, on pasteboard: NSPasteboard = .general) -> Bool {
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        item.setData(bytes, forType: pasteboardMidiType)
        pasteboard.clearContents()
        return pasteboard.writeObjects([item])
    }

    /// The click's copy: writes the clip with no tempo event (the same writer as the drag) and puts
    /// it on the clipboard. False (and a log line) when either step fails.
    static func copy(_ chord: Chord, voicing: Voicing, bars: Int, key: String?,
                     in dir: URL = ChordClip.directory, on pasteboard: NSPasteboard = .general) -> Bool {
        guard let clip = store(chord, voicing: voicing, bars: bars, bpm: nil, key: key, in: dir) else { return false }
        guard put(clip.bytes, file: clip.url, on: pasteboard) else {
            AppLog.log("chord clip: could not put \(clip.url.lastPathComponent) on the clipboard")
            return false
        }
        return true
    }
}
