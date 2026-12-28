import Foundation

enum RuleOutSource: String, CaseIterable {
    case topKeys = "top-3 option-click"
    case reset = "RULED OUT chip"
    case newSong = "new song"
}

struct KeyRuling: Equatable {
    let file: URL
    let name: String
    let mask: UInt32

    var live: Bool { file == Result.liveFile || file.path.hasPrefix("/live-song-") }

    func matches(_ r: Result) -> Bool { file == r.file && name == r.name }

    func applied(to r: Result) -> Result {
        guard matches(r), mask != 0, let ranking = r.ranking else { return r }
        var out = r
        out.keys = ranking.choices(mask)
        out.ruledOut = mask
        if r.isLive || r.isListenEntry, out.keys.first?.0 != r.keys.first?.0 { out.keyLocked = false }
        return out
    }
}

extension Result {
    var ruledOutNames: [String] {
        (0..<KeyRanking.count).filter { KeyRanking.ruledOut(ruledOut, $0) }.map { KeyRanking.name($0) }
    }
}
