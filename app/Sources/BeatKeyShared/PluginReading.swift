import Foundation

public struct PluginReading: Equatable {
    public var name: String
    public var keys: [String]
    public var percents: [Double]
    public var bpm: Double
    public var bpmExact: Double?
    public var tuningCents: Double?
    public var chroma: [Double]?

    public init(name: String, keys: [String], percents: [Double], bpm: Double, bpmExact: Double?, tuningCents: Double?, chroma: [Double]?) {
        self.name = name
        self.keys = keys
        self.percents = percents
        self.bpm = bpm
        self.bpmExact = bpmExact
        self.tuningCents = tuningCents
        self.chroma = chroma
    }

    public var userInfo: [String: Any] {
        var out: [String: Any] = ["name": name, "keys": keys, "percents": percents, "bpm": bpm]
        out["bpmExact"] = bpmExact
        out["tuningCents"] = tuningCents
        out["chroma"] = chroma
        return out
    }

    public init?(_ info: [String: Any]) {
        guard let name = info["name"] as? String, let keys = info["keys"] as? [String], let percents = info["percents"] as? [Double],
              keys.count == percents.count, let bpm = info["bpm"] as? Double, bpm.isFinite, bpm > 0 else { return nil }
        let chroma = info["chroma"] as? [Double]
        self.init(name: name, keys: keys, percents: percents, bpm: bpm, bpmExact: info["bpmExact"] as? Double,
                  tuningCents: info["tuningCents"] as? Double, chroma: chroma?.count == 12 ? chroma : nil)
    }
}
