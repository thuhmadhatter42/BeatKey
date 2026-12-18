import Foundation

// The app's stores behind the readout: the reference pitch and the recent readings (UserDefaults).
// The values they hold are the shared face's (Face/Reading.swift).

/// The reference pitch, remembered between launches.
final class TuningSettings: ObservableObject {
    static let key = Tuning.defaultsKey
    private let defaults: UserDefaults

    @Published var reference: Double {
        didSet {
            let c = Tuning.clamp(reference)
            if c != reference { reference = c; return }
            defaults.set(reference, forKey: TuningSettings.key)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.object(forKey: TuningSettings.key) as? Double
        reference = Tuning.clamp(saved ?? Tuning.defaultReference)
    }
}

final class RecentStore: ObservableObject {
    static let key = "recentReadings"
    static let limit = 30

    @Published private(set) var readings: [Reading]
    private let defaults: UserDefaults

    /// Saved history this build could not read, kept aside (not wiped by the next save).
    static let unreadableKey = "recentReadings.unreadable"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        var saved: [Reading] = []
        if let data = defaults.data(forKey: RecentStore.key) {
            do { saved = try JSONDecoder().decode([Reading].self, from: data) }
            catch {
                defaults.set(data, forKey: RecentStore.unreadableKey)
                AppLog.log("recent readings: saved history could not be read (\(error)); kept aside as \(RecentStore.unreadableKey), starting empty")
            }
        }
        readings = Array(saved.prefix(RecentStore.limit))
    }

    /// A file read again replaces its earlier entry and moves to the top. A file nothing could be
    /// read from is not a reading.
    func record(_ r: Result, now: Date = Date()) {
        guard r.bpm != nil || !r.keys.isEmpty else { return }
        var list = readings.filter { $0.path != r.file.path }
        list.insert(Reading(r, date: now), at: 0)
        readings = Array(list.prefix(RecentStore.limit))
        save()
    }

    /// A recent reading's file was renamed: the entry keeps its place and date and points at the new path.
    func moved(from oldPath: String, to url: URL) {
        guard let i = readings.firstIndex(where: { $0.path == oldPath }) else { return }
        readings[i] = Reading(readings[i].result.moved(to: url), date: readings[i].date)
        save()
    }

    func clear() {
        readings = []
        save()
    }

    private func save() {
        do { defaults.set(try JSONEncoder().encode(readings), forKey: RecentStore.key) }
        catch { AppLog.log("recent readings: could not be saved (\(error))") }
    }
}
