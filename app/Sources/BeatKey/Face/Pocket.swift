import AppKit
import Foundation

enum LevelMeter {
    static let floorDB: Float = -54

    static func scale(_ peak: Float) -> Float {
        guard peak > 0 else { return 0 }
        let db = 20 * log10(min(peak, 1))
        return max(0, min(1, (db - floorDB) / -floorDB))
    }

    static func lit(_ level: Float, count: Int) -> Int {
        Int((max(0, min(1, level)) * Float(count)).rounded())
    }
}

enum Clipboard {
    static func link(_ text: String?) -> String? {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty,
              !t.contains(where: { $0.isWhitespace }),
              let u = URL(string: t), let scheme = u.scheme?.lowercased(),
              scheme == "http" || scheme == "https", u.host != nil else { return nil }
        return t
    }

    static func currentLink(_ pb: NSPasteboard = .general) -> String? { link(pb.string(forType: .string)) }
}

struct PocketState {
    var readout: Readout = .idle
    var dropTargeted = false
    var listening = false
    var source = "System Audio"
    var level: Float = 0
    var url = ""
    var busy = false
    var canAnalyzeSelection = false
    var needsLogin = false
    var clipboardLink: String? = nil
    var daw: String? = nil
    var recents: [Reading] = []
    var newSongKeys: String? = nil
    var held = false
    var holdKeys: String? = nil
    var advanced = false
    var harmony = HarmonyPrefs()
    var miniOpen = false
    var help = false
    var colorOpen = false
    var wheelColor: Accent? = nil
    var surface = FaceSurface.app
    var status: FaceStatus? = nil
    var sessionTempo: String? = nil
    var downloadMenu: DownloadMenu? = nil
    var downloadFormat = DownloadFormat.standard
    var manualKey: ManualKey? { result?.pin }

    var result: Result? {
        if case .result(let r, _, _, _, _) = readout { return r }
        return nil
    }
    var options: ResultOptions? {
        if case .result(_, _, _, _, let o) = readout { return o }
        return nil
    }

    var downloadLit: Bool { Faceplate.isLit(url, busy: busy) && !needsLogin }
    var clipboardReady: Bool {
        !busy && !needsLogin && clipboardLink != nil && url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    var canHold: Bool { held || (listening && result != nil) }
    var canSend: Bool { result.map { $0.bpm != nil || $0.keyInUse != nil } ?? false }
    var canAutoTune: Bool { result?.keyInUse.flatMap { KeyNames.parse($0.name) } != nil }

    var lamp: Lamp? {
        guard let r = result else {
            if case .listening = readout { return .listening }
            if case .working = readout { return .listening }
            return nil
        }
        return options?.live?.lamp ?? Lamp.of(r.keys)
    }

    var confidence: Double? { result?.keyInUse.map { Double(max(0, min(100, $0.percent))) / 100 } }

    var scale: Scale? { result?.keyInUse.flatMap { Scale.of($0.name) } }

    var lampWord: String? {
        guard let l = lamp else { return nil }
        return (held ? "HELD · " : "") + l.spoken.uppercased()
    }
}

enum ShownSource: Equatable { case listen, file }
