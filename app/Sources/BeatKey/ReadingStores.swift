import Foundation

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

struct SavedLink: Codable, Equatable {
    let url: String
    let name: String
    let date: Date
}

final class RecentStore: ObservableObject {
    static let key = "recentReadings"
    static let limit = 30
    static let linksKey = "downloadLinks"
    static let linksLimit = 1000

    @Published private(set) var readings: [Reading]
    @Published private(set) var links: [SavedLink]
    private let defaults: UserDefaults

    static let unreadableKey = "recentReadings.unreadable"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved: [Reading] = RecentStore.load(defaults, key: RecentStore.key, aside: RecentStore.unreadableKey)
        readings = Array(saved.prefix(RecentStore.limit))
        links = RecentStore.load(defaults, key: RecentStore.linksKey, aside: RecentStore.linksKey + ".unreadable")
    }

    private static func load<T: Decodable>(_ defaults: UserDefaults, key: String, aside: String) -> [T] {
        guard let data = defaults.data(forKey: key) else { return [] }
        do { return try JSONDecoder().decode([T].self, from: data) }
        catch {
            defaults.set(data, forKey: aside)
            AppLog.log("recent readings: saved history could not be read (\(error)); kept aside as \(aside), starting empty")
            return []
        }
    }

    func record(_ r: Result, now: Date = Date()) {
        guard r.bpm != nil || !r.keys.isEmpty || r.link != nil else { return }
        var entry = Reading(r, date: now)
        entry.link = r.link ?? readings.first { $0.path == r.file.path }?.link
        var list = readings.filter { $0.path != r.file.path }
        list.insert(entry, at: 0)
        readings = Array(list.prefix(RecentStore.limit))
        if let url = r.link { remember(SavedLink(url: url, name: r.name, date: now)) }
        save()
    }

    func moved(from oldPath: String, to url: URL) {
        guard let i = readings.firstIndex(where: { $0.path == oldPath }) else { return }
        readings[i] = Reading(readings[i].result.moved(to: url), date: readings[i].date)
        save()
    }

    var needsLinks: Bool { readings.contains { $0.link == nil } }

    func attach(_ entries: [(url: String, name: String)], downloadedTo folder: URL) {
        let urls = Dictionary(grouping: entries, by: \.name).mapValues { Set($0.map(\.url)) }
        let home = folder.resolvingSymlinksInPath().path
        var found = 0
        for i in readings.indices where readings[i].link == nil {
            let r = readings[i]
            guard URL(fileURLWithPath: r.path).deletingLastPathComponent().resolvingSymlinksInPath().path == home,
                  let matches = urls[r.name], matches.count == 1, let url = matches.first else { continue }
            readings[i].link = url
            remember(SavedLink(url: url, name: r.name, date: r.date))
            found += 1
        }
        guard found > 0 else { return }
        links.sort { $0.date < $1.date }
        save()
        AppLog.log("recent readings: \(found) link(s) taken from the DL LINKS files")
    }

    func clear() {
        readings = []
        links = []
        save()
    }

    private func remember(_ link: SavedLink) {
        var list = links.filter { $0.url != link.url || $0.name != link.name }
        list.append(link)
        links = Array(list.suffix(RecentStore.linksLimit))
    }

    private func save() {
        do {
            let encoder = JSONEncoder()
            defaults.set(try encoder.encode(readings), forKey: RecentStore.key)
            if !links.isEmpty || defaults.data(forKey: RecentStore.linksKey) != nil {
                defaults.set(try encoder.encode(links), forKey: RecentStore.linksKey)
            }
        } catch { AppLog.log("recent readings: could not be saved (\(error))") }
    }
}
