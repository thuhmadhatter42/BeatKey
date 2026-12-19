import Foundation

public struct KeyRanking: Equatable {
    public struct Entry: Equatable, Codable {
        public let key: Int
        public let share: Double
        public init(key: Int, share: Double) { self.key = key; self.share = share }
    }

    public let entries: [Entry]

    public static let count = 24
    public static let shown = 3
    public static let mostRuledOut = count - shown

    public init?(entries: [Entry]) {
        guard entries.count == KeyRanking.count,
              Set(entries.map { $0.key }) == Set(0..<KeyRanking.count),
              entries.allSatisfy({ $0.share.isFinite && $0.share >= 0 })
        else { return nil }
        self.entries = entries
    }

    public init?(ranks: [Int8], shares: [Double]) {
        guard ranks.count == shares.count else { return nil }
        self.init(entries: zip(ranks, shares).map { Entry(key: Int($0), share: $1) })
    }

    public init?(json any: Any?) {
        guard let list = any as? [Any] else { return nil }
        var entries: [Entry] = []
        for item in list {
            guard let pair = item as? [Any], pair.count == 2,
                  let k = (pair[0] as? NSNumber)?.intValue, let s = (pair[1] as? NSNumber)?.doubleValue
            else { return nil }
            entries.append(Entry(key: k, share: s))
        }
        self.init(entries: entries)
    }

    public var json: [[Any]] { entries.map { [$0.key, $0.share] } }

    public static func bit(_ key: Int) -> UInt32 { key >= 0 && key < count ? 1 << UInt32(key) : 0 }

    public static func index(of name: String) -> Int? {
        KeyNames.parse(name).map { 2 * $0.pitchClass + ($0.minor ? 1 : 0) }
    }

    public static func name(_ key: Int) -> String { KeyNames.name(key / 2, minor: key % 2 == 1) }

    public static func ruledOut(_ mask: UInt32, _ key: Int) -> Bool { mask & bit(key) != 0 }

    public static func adding(_ key: Int, to mask: UInt32) -> UInt32 {
        let next = mask | bit(key)
        return next == mask || next.nonzeroBitCount > mostRuledOut ? mask : next
    }

    public func allowed(_ mask: UInt32) -> [Entry] { entries.filter { !KeyRanking.ruledOut(mask, $0.key) } }

    public func keyInUse(_ mask: UInt32) -> Int? { allowed(mask).first?.key }

    public func choices(_ mask: UInt32) -> [(String, Int)] {
        let live = allowed(mask)
        let total = live.reduce(0) { $0 + $1.share }
        return live.prefix(KeyRanking.shown).map { e in
            (KeyRanking.name(e.key), total > 0 ? Int((100 * e.share / total).rounded(.toNearestOrEven)) : 0)
        }
    }
}

extension KeyRanking: Codable {
    public init(from decoder: Decoder) throws {
        let entries = try decoder.singleValueContainer().decode([Entry].self)
        guard let ranking = KeyRanking(entries: entries) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "not a ranking of the 24 keys"))
        }
        self = ranking
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(entries)
    }
}
