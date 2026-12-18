import Foundation

struct TempoSteady {
    static let window = 4
    static let band = 0.05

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
        whole = TempoSteady.crossing(recent)
        return whole
    }

    static func crossing(_ readings: [Double]) -> Double? {
        guard readings.count == window else { return nil }
        let n = (readings.reduce(0, +) / Double(readings.count)).rounded()
        let near = readings.allSatisfy { abs($0 - n) <= band + 1e-9 }
        let above = readings.contains { $0 > n }, below = readings.contains { $0 < n }
        return near && above && below ? n : nil
    }
}
