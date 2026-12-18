import Foundation

struct KeyLock {
    static let readings = 5

    private var top: String?
    private var streak = 0

    mutating func reset() {
        top = nil
        streak = 0
    }

    mutating func feed(_ name: String?) -> Bool {
        guard let name else {
            reset()
            return false
        }
        if name == top { streak += 1 } else { top = name; streak = 1 }
        return streak >= KeyLock.readings
    }
}
