import Foundation

enum PTSLRenderName {
    struct Clip: Equatable {
        let root: String
        let fileID: String
        var start = 0
        var end = 0
    }

    typealias Call = (PTSLClient.Command, [String: Any]) throws -> [String: Any]

    static let fileMark = "-BeatKey_"

    static func clips(_ r: [String: Any]) -> [Clip] {
        ((r["clip_list"] as? [[String: Any]]) ?? []).compactMap { c in
            guard (c["clip_type"] as? String) == "ClipType_Audio", let root = c["clip_root_name"] as? String,
                  let id = c["file_id"] as? String, !id.isEmpty,
                  let start = position(c["src_start_point"]), let end = position(c["src_end_point"]) else { return nil }
            return Clip(root: root, fileID: id, start: start, end: end)
        }
    }

    private static func position(_ point: Any?) -> Int? {
        let p = (point as? [String: Any])?["position"]
        return (p as? NSNumber)?.intValue ?? (p as? String).flatMap { Int($0) }
    }

    static func files(_ r: [String: Any]) -> [String: String] {
        var out: [String: String] = [:]
        for f in (r["file_locations"] as? [[String: Any]]) ?? [] {
            if let id = f["file_id"] as? String, let path = f["path"] as? String { out[id] = path }
        }
        return out
    }

    static func wholeFile(_ clips: [Clip]) -> [String: Clip] {
        var out: [String: Clip] = [:]
        for c in clips where c.start == 0 {
            guard let had = out[c.fileID] else { out[c.fileID] = c; continue }
            if c.end > had.end || (c.end == had.end && c.root.count < had.root.count) { out[c.fileID] = c }
        }
        return out
    }

    static func base(_ path: String) -> String { URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent }

    static func named(_ path: String, _ root: String) -> Bool {
        let b = base(path)
        return b == root || b.hasPrefix(root + ".")
    }

    static func toRename(clips: [Clip], files: [String: String], suffix: String) -> [Clip] {
        wholeFile(clips).values.filter { c in
            guard let path = files[c.fileID] else { return false }
            return c.root.contains("-\(suffix)_") && base(path).contains(fileMark) && !named(path, c.root)
        }.sorted { $0.root < $1.root }
    }

    static func run(suffix: String, port: UInt16 = PTSLClient.port) -> String {
        let client: PTSLClient
        do {
            client = try PTSLClient(port: port)
            try client.register()
        } catch {
            return "ERROR render rename: Pro Tools did not take the connection (\(error)); the file keeps Pro Tools' name"
        }
        return run(suffix: suffix, call: { try client.call($0, $1) })
    }

    static func run(suffix: String, call: Call, tries: Int = 20, pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) -> String {
        do {
            var due: [Clip] = []
            for n in 0..<tries {
                pause(n == 0 ? 1 : 0.5)
                due = toRename(clips: clips(try call(.getClipList, [:])), files: try audioFiles(call), suffix: suffix)
                if !due.isEmpty { break }
            }
            guard !due.isEmpty else {
                return "ERROR render rename: no new \(fileMark)NN file whose clip name has -\(suffix)_ showed up; the file keeps Pro Tools' name"
            }
            var refused: [String: String] = [:]
            for c in due {
                do { _ = try call(.renameTargetClip, ["clip_name": c.root, "new_name": c.root, "rename_file": true]) }
                catch { refused[c.root] = "\(error)" }
            }
            let now = try audioFiles(call)
            var failed = false
            let lines = due.map { c -> String in
                let path = now[c.fileID] ?? ""
                let file = URL(fileURLWithPath: path).lastPathComponent
                let said = refused[c.root].map { " (Pro Tools said: \($0))" } ?? ""
                if named(path, c.root) { return "\"\(c.root)\" file now \(file)\(said)" }
                failed = true
                return "\"\(c.root)\" file still \(file)\(said)"
            }
            return (failed ? "ERROR " : "") + "render rename: " + lines.joined(separator: "; ")
        } catch {
            return "ERROR render rename: \(error); the file keeps Pro Tools' name"
        }
    }

    private static func audioFiles(_ call: Call) throws -> [String: String] {
        files(try call(.getFileLocation, ["file_filters": ["FLTFilter_AudioFiles"]]))
    }
}
