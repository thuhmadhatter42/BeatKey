import Foundation

extension SpellingSettings {
    @discardableResult
    func ruleOut(_ key: String, of result: Result, from source: RuleOutSource) -> Bool {
        guard let ranking = result.ranking else {
            AppLog.log("ERROR ruleout: \(key) from \(source.rawValue), but \(result.name) carries no ranking to refill from")
            return false
        }
        guard let index = KeyRanking.index(of: key) else {
            AppLog.log("ERROR ruleout: could not resolve \"\(key)\" (from \(source.rawValue)); unchanged")
            return false
        }
        let name = KeyRanking.name(index)
        let next = KeyRanking.adding(index, to: result.ruledOut)
        guard next != result.ruledOut else {
            AppLog.log("ERROR ruleout: \(name) from \(source.rawValue) refused: "
                       + (KeyRanking.ruledOut(result.ruledOut, index) ? "already ruled out" : "only \(KeyRanking.shown) keys would be left"))
            return false
        }
        if let m = manualKey, m.matches(result), m.isKey(name) {
            manualKey = nil
            AppLog.log("ruleout: the key set by hand (\(name)) was ruled out, so detection takes over")
        }
        ruling = KeyRuling(file: result.file, name: result.name, mask: next)
        let shown = ranking.choices(next).map { "\($0.0) \($0.1)%" }.joined(separator: ", ")
        AppLog.log("ruleout: \(name) ruled out from \(source.rawValue) for \(result.name) · \(next.nonzeroBitCount) out · now \(shown)")
        return true
    }

    @discardableResult
    func clearRuling(from source: RuleOutSource) -> Bool {
        guard let r = ruling else {
            AppLog.log("ERROR ruleout: clear from \(source.rawValue), but nothing is ruled out")
            return false
        }
        ruling = nil
        AppLog.log("ruleout: \(r.mask.nonzeroBitCount) key(s) back for \(r.name) (\(source.rawValue))")
        return true
    }
}
