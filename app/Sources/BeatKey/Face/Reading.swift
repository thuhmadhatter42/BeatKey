import Foundation

// The readout's own logic (tempo cycling, tuning, confidence, recent readings), kept out of the
// views so it can be tested.

// TempoFactor, Tempo (text, split), Tuning and TuningMeter live in BeatKeyShared (Tempo.swift,
// Tuning.swift): the plug-in's face shares them. The app's reading-shaped helpers are here.
extension Tempo {
    /// The BPM as the LCD shows it: two decimals when measured (140.82), else the analyzer's own
    /// text ("142.0"), times the factor. nil = no BPM.
    static func text(_ r: Result, factor: TempoFactor = .one) -> String? {
        text(bpm: r.bpm, exact: r.bpmExact, steady: r.bpmSteady, factor: factor)
    }

    /// The whole-number reading that is in the file name, beside a decimal one; nil when the two
    /// would say the same thing (no decimal measured).
    static func rounded(_ r: Result, factor: TempoFactor = .one) -> String? {
        guard r.bpmExact != nil, let v = (text(r, factor: factor)).flatMap(Double.init) else { return nil }
        return String(Int(v.rounded()))
    }
}

enum KeyConfidence: Equatable {
    case locked, unsure, none

    static let lockedMin = 35

    static func of(_ r: Result) -> KeyConfidence {
        guard let top = r.keys.first else { return .none }
        return r.keyLocked ?? (top.1 >= lockedMin) ? .locked : .unsure
    }

    static func named(_ keys: [(String, Int)]) -> [(String, Int)] {
        (keys.first?.1 ?? 0) > 0 ? keys : []
    }
}

extension Faceplate {
    /// The status line under the key: "LOCKED 85%", or for an unsure key the candidates it is
    /// choosing between ("UNSURE · Cm 41 · Eb 22 · Gm 18"). nil when there is no key.
    static func confidenceLine(_ r: Result) -> String? {
        let keys = r.keys
        switch KeyConfidence.of(r) {
        case .none: return nil
        case .locked: return "LOCKED \(keys[0].1)%"
        case .unsure: return "UNSURE · " + keys.prefix(3).map { "\($0.0) \($0.1)" }.joined(separator: " · ")
        }
    }
}

// MARK: recent readings

struct Reading: Codable, Equatable {
    struct Key: Codable, Equatable { let name: String; let percent: Int }
    let path: String
    let name: String
    let bpm: String?
    let bpmExact: Double?
    let tuningCents: Double?
    let chroma: [Double]?
    let keys: [Key]
    let ranking: KeyRanking?
    let locked: Bool?
    let date: Date
    var link: String?

    init(_ r: Result, date: Date = Date()) {
        path = r.file.path; name = r.name; bpm = r.bpm
        bpmExact = r.bpmExact; tuningCents = r.tuningCents; chroma = r.chroma
        keys = r.keys.map { Key(name: $0.0, percent: $0.1) }
        ranking = r.ranking
        locked = r.keyLocked
        link = r.link
        self.date = date
    }

    var result: Result {
        Result(file: URL(fileURLWithPath: path), name: name, bpm: bpm, keys: KeyConfidence.named(keys.map { ($0.name, $0.percent) }),
               bpmExact: bpmExact, tuningCents: tuningCents, chroma: chroma,
               keyLocked: locked ?? (path.hasPrefix("/live/") ? false : nil), ranking: ranking, link: link)
    }

    var title: String {
        var parts = [name]
        if let b = Tempo.text(result) { parts.append("\(b) BPM") }
        if let k = result.keys.first { parts.append(k.0) }
        return parts.joined(separator: " · ")
    }
}
