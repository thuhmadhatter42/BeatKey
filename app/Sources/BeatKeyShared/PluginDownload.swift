import Foundation

public enum PluginDownload {
    public static let requestName = Notification.Name("com.jshriver.beatkey.download")
    public static let replyName = Notification.Name("com.jshriver.beatkey.downloaded")
    public static let quietTimeout: TimeInterval = 45

    public enum Kind: String {
        case download, importAudio = "import", analyzeSelection = "selection"

        public var proto: Int { self == .download ? 1 : 2 }
        public var button: String { word.uppercased() }
        public var word: String {
            switch self {
            case .download: return "download"
            case .importAudio: return "import audio"
            case .analyzeSelection: return "analyze selection"
            }
        }
        public var source: PluginErrorLog.Source {
            switch self {
            case .download: return .download
            case .importAudio: return .importAudio
            case .analyzeSelection: return .analyzeSelection
            }
        }
    }

    public struct Request: Equatable {
        public var kind: Kind = .download
        public var path = ""
        public var requestID: String
        public var url: String
        public var placement: DownloadPlacement?
        public var hostBundleID: String
        public var hostName: String
        public var hostPid: Int
        public var proto: Int { kind.proto }

        public init(requestID: String, kind: Kind = .download, url: String = "", placement: DownloadPlacement? = nil, path: String = "",
                    hostBundleID: String, hostName: String, hostPid: Int) {
            self.requestID = requestID
            self.kind = kind
            self.path = path
            self.url = url
            self.placement = placement
            self.hostBundleID = hostBundleID
            self.hostName = hostName
            self.hostPid = hostPid
        }

        public var userInfo: [String: Any] {
            ["requestID": requestID, "kind": kind.rawValue, "path": path, "url": url, "placement": placement?.wire ?? "", "hostBundleID": hostBundleID,
             "hostName": hostName, "hostPid": hostPid, "proto": proto]
        }

        public static func decode(_ info: [AnyHashable: Any]?) -> (request: Request?, requestID: String?, refusal: String?) {
            guard let info else { return (nil, nil, "no payload") }
            guard let rid = info["requestID"] as? String, !rid.isEmpty, rid.count <= 64 else { return (nil, nil, "no requestID") }
            let word = info["kind"] as? String ?? Kind.download.rawValue
            guard let kind = Kind(rawValue: word), let p = (info["proto"] as? NSNumber)?.intValue, p == kind.proto else {
                return (nil, rid, "\(word) in protocol \(info["proto"] ?? "none") is unknown; update the plug-in and the app together")
            }
            func request(url: String = "", placement: DownloadPlacement? = nil, path: String = "") -> Request {
                Request(requestID: rid, kind: kind, url: url, placement: placement, path: path, hostBundleID: info["hostBundleID"] as? String ?? "",
                        hostName: info["hostName"] as? String ?? "", hostPid: (info["hostPid"] as? NSNumber)?.intValue ?? 0)
            }
            switch kind {
            case .download: break
            case .analyzeSelection: return (request(), rid, nil)
            case .importAudio:
                guard let path = info["path"] as? String, path.hasPrefix("/") else { return (nil, rid, "no file to read") }
                return (request(path: path), rid, nil)
            }
            guard let url = info["url"] as? String, PluginDownload.isLink(url) else { return (nil, rid, "that is not an http(s) link") }
            let wire = info["placement"] as? String ?? ""
            let placement = DownloadPlacement(wire: wire)
            if !wire.isEmpty && placement == nil { return (nil, rid, "placement \"\(wire)\" is unknown") }
            return (request(url: url.trimmingCharacters(in: .whitespacesAndNewlines), placement: placement), rid, nil)
        }
    }

    public struct Reply: Equatable {
        public var requestID: String
        public var final: Bool
        public var ok: Bool
        public var message: String
        public var path: String
        public var imported: Bool
        public var bpm: String
        public var key: String
        public var reading: PluginReading?

        public init(requestID: String, final: Bool, ok: Bool, message: String, path: String = "", imported: Bool = false,
                    bpm: String = "", key: String = "", reading: PluginReading? = nil) {
            self.requestID = requestID
            self.final = final
            self.ok = ok
            self.message = message
            self.path = path
            self.imported = imported
            self.bpm = bpm
            self.key = key
            self.reading = reading
        }

        public static func progress(_ requestID: String, _ message: String) -> Reply {
            Reply(requestID: requestID, final: false, ok: true, message: message)
        }

        public var userInfo: [String: Any] {
            var out: [String: Any] = ["requestID": requestID, "final": final, "ok": ok, "message": message, "path": path,
                                      "imported": imported, "bpm": bpm, "key": key]
            out["reading"] = reading?.userInfo
            return out
        }

        public static func decode(_ info: [AnyHashable: Any]?) -> Reply? {
            guard let info, let rid = info["requestID"] as? String, let ok = (info["ok"] as? NSNumber)?.boolValue else { return nil }
            return Reply(requestID: rid, final: (info["final"] as? NSNumber)?.boolValue ?? true, ok: ok,
                         message: info["message"] as? String ?? "", path: info["path"] as? String ?? "",
                         imported: (info["imported"] as? NSNumber)?.boolValue ?? false,
                         bpm: info["bpm"] as? String ?? "", key: info["key"] as? String ?? "",
                         reading: (info["reading"] as? [String: Any]).flatMap(PluginReading.init))
        }
    }

    public static func isLink(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, !t.contains(where: { $0.isWhitespace }), let u = URL(string: t),
              let s = u.scheme?.lowercased(), s == "http" || s == "https", u.host != nil else { return false }
        return true
    }

    public static func isProTools(bundleID: String, name: String) -> Bool {
        bundleID.lowercased().hasPrefix("com.avid.protools") || name.lowercased().contains("pro tools")
    }
}

public struct DownloadPlacement: Equatable, Hashable {
    public enum Destination: String, CaseIterable { case newTrack, clipList }
    public enum Location: String, CaseIterable { case selection, sessionStart, songStart, spot }

    public var destination: Destination
    public var location: Location?

    public init(destination: Destination, location: Location?) {
        self.destination = destination
        self.location = destination == .clipList ? nil : (location ?? .selection)
    }

    public static let all: [DownloadPlacement] =
        Location.allCases.map { DownloadPlacement(destination: .newTrack, location: $0) } + [DownloadPlacement(destination: .clipList, location: nil)]

    public var wire: String { location.map { "\(destination.rawValue).\($0.rawValue)" } ?? destination.rawValue }

    public init?(wire: String) {
        let parts = wire.split(separator: ".").map(String.init)
        guard let d = parts.first.flatMap(Destination.init(rawValue:)) else { return nil }
        if d == .clipList { guard parts.count == 1 else { return nil }; self.init(destination: d, location: nil); return }
        guard parts.count == 2, let l = Location(rawValue: parts[1]) else { return nil }
        self.init(destination: d, location: l)
    }

    public var label: String {
        switch (destination, location) {
        case (.clipList, _): return "Clip List"
        case (_, .selection?), (_, nil): return "New Track at Cursor"
        case (_, .sessionStart?): return "New Track at Session Start"
        case (_, .songStart?): return "New Track at Song Start"
        case (_, .spot?): return "New Track, Spot at Cursor"
        }
    }

    public var ptslDestination: String { destination == .clipList ? "MDestination_ClipList" : "MDestination_NewTrack" }
    public var ptslLocation: String {
        switch location {
        case .selection?: return "MLocation_Selection"
        case .sessionStart?: return "MLocation_SessionStart"
        case .songStart?: return "MLocation_SongStart"
        case .spot?: return "MLocation_Spot"
        case nil: return "MLocation_None"
        }
    }
}

public struct DownloadHistory: Equatable {
    public static let limit = 4
    public private(set) var picks: [DownloadPlacement]

    public init(picks: [DownloadPlacement] = []) { self.picks = Array(picks.prefix(DownloadHistory.limit)) }

    public init(wires: [String]) { self.init(picks: wires.compactMap(DownloadPlacement.init(wire:))) }

    public var wires: [String] { picks.map(\.wire) }

    public mutating func record(_ p: DownloadPlacement) {
        picks.removeAll { $0 == p }
        picks.insert(p, at: 0)
        if picks.count > DownloadHistory.limit { picks.removeLast(picks.count - DownloadHistory.limit) }
    }
}
