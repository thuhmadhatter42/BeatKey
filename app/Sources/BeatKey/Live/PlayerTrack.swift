import Foundation

struct PlayerFormat {
    let label: String
    let key: String
    let bundleID: String
    let note: Notification.Name
    let requiredKeys: [String]
    let identityKey: String?

    static let spotify = PlayerFormat(label: "spotify", key: "spotify", bundleID: "com.spotify.client",
                                      note: Notification.Name("com.spotify.client.PlaybackStateChanged"),
                                      requiredKeys: ["Name", "Track ID"], identityKey: "Track ID")
    static let music = PlayerFormat(label: "apple music", key: "music", bundleID: "com.apple.Music",
                                    note: Notification.Name("com.apple.Music.playerInfo"),
                                    requiredKeys: ["Name"], identityKey: "PersistentID")

    func missing(_ info: [AnyHashable: Any]) -> [String] {
        requiredKeys.filter { (info[$0] as? String).map(\.isEmpty) ?? true }
    }
}

final class PlayerTrack {
    static let spotify = PlayerTrack(.spotify)
    static let music = PlayerTrack(.music)
    static let all = [spotify, music]

    static func listenAll() { all.forEach { $0.listen() } }

    let format: PlayerFormat
    private(set) var playing: NowPlayingEntry?
    var onChange: ((String) -> Void)?
    private var last: String?
    private var observer: NSObjectProtocol?

    init(_ format: PlayerFormat) { self.format = format }

    func listen() {
        guard observer == nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(forName: format.note, object: nil, queue: .main) { [weak self] n in
            self?.heard(n.userInfo)
        }
    }

    func heard(_ info: [AnyHashable: Any]?) {
        let state = (info?["Player State"] as? String) ?? "unknown"
        let name = (info?["Name"] as? String) ?? "-"
        AppLog.log("songname: \(format.label) \(state.lowercased()) \(name)")
        if state == "Playing", let info {
            let missing = format.missing(info)
            if !missing.isEmpty { AppLog.log("ERROR songname: \(format.label) notification is missing \(missing.joined(separator: ", "))") }
        }
        playing = PlayerTrack.entry(format, info)
        guard let e = playing else {
            if last == nil { last = PlayerTrack.track(format, info)?.identity }
            return
        }
        guard e.identity != last else { return }
        last = e.identity
        onChange?(e.title)
    }

    static func entry(_ format: PlayerFormat, _ info: [AnyHashable: Any]?) -> NowPlayingEntry? {
        guard info?["Player State"] as? String == "Playing" else { return nil }
        return track(format, info)
    }

    private static func track(_ format: PlayerFormat, _ info: [AnyHashable: Any]?) -> NowPlayingEntry? {
        guard let i = info, format.missing(i).isEmpty, let name = i["Name"] as? String else { return nil }
        let artist = (i["Artist"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let title = artist.map { "\($0) - \(name)" } ?? name
        let identity = format.identityKey.flatMap { i[$0] }.map { "\($0)" } ?? title
        return NowPlayingEntry(key: format.key, identity: identity, title: title)
    }
}
