import Foundation

struct TempoSteady {
    static let window = 4
    static let enterBand = 0.25
    static let leaveBand = 0.4

    private var recent: [Double] = []
    private(set) var whole: Double?

    mutating func reset() {
        recent = []
        whole = nil
    }

    mutating func feed(_ exact: Double?) -> Double? {
        guard let v = exact else { return nil }
        guard v.isFinite, v > 0 else {
            AppLog.log("listen: tempo reading \(v) is not a tempo; the readout keeps its last value")
            return whole
        }
        recent.append(v)
        if recent.count > TempoSteady.window { recent.removeFirst(recent.count - TempoSteady.window) }
        if let w = whole, abs(v - w) > TempoSteady.leaveBand { whole = nil }
        if whole == nil, recent.count == TempoSteady.window {
            let n = (recent.reduce(0, +) / Double(recent.count)).rounded()
            if recent.allSatisfy({ abs($0 - n) <= TempoSteady.enterBand }) { whole = n }
        }
        return whole
    }
}
