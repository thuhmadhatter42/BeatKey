import AppKit

struct LiveScript {
    static let version = "2"
    static let ports: ClosedRange<UInt16> = 11041...11048

    struct View: Equatable {
        let clipOpen: Bool
        let drawing: Bool
        let selected: Int
        let quietFor: Double
        let why: String
    }

    enum Put: Equatable { case added, staged }

    let port: UInt16

    static func of(pid: pid_t, ports: ClosedRange<UInt16> = LiveScript.ports, timeout: TimeInterval = 1.5) throws -> LiveScript {
        var old = false
        for port in ports {
            guard let pong = try? UDP.request(OSC.Message("/beatkey/ping"), port: port, timeout: timeout),
                  pong.address == "/beatkey/pong" else { continue }
            guard let owner = pong.int(3) else { old = true; continue }
            guard owner == Int(pid) else { continue }
            guard pong.string(0) == version else { throw DAWError(LiveSetup.restart) }
            return LiveScript(port: port)
        }
        throw DAWError(old ? LiveSetup.restart : LiveSetup.silent(pid: pid))
    }

    func view() throws -> View {
        let r = try ask("/beatkey/view")
        return View(clipOpen: r.int(0) == 1, drawing: r.int(1) == 1, selected: r.int(2) ?? 0, quietFor: r.float(3) ?? 0, why: r.string(4) ?? "")
    }

    func draw(_ on: Bool) throws { _ = try ask("/beatkey/draw", [.int(on ? 1 : 0)]) }

    func put(_ chord: ClipChord, at place: String?, exactly: Bool) throws -> Put {
        let head: [OSC.Arg] = [.int(Int32(max(1, chord.bars))), .int(Int32(ChordClip.velocity)), .int(exactly ? 1 : 0), .string(place ?? "")]
        let r = try ask("/beatkey/chord", head + chord.notes.map { .int(Int32($0)) })
        return r.address == "/beatkey/staged" ? .staged : .added
    }

    func unstage() throws { _ = try ask("/beatkey/unstage") }

    func landed() throws { _ = try ask("/beatkey/landed") }

    private func ask(_ address: String, _ args: [OSC.Arg] = []) throws -> OSC.Message {
        let r: OSC.Message
        do { r = try UDP.request(OSC.Message(address, args), port: port, timeout: 2) } catch { throw DAWError("Live stopped answering. Try again.") }
        guard r.address != "/beatkey/error" else { throw DAWError(r.string(0) ?? "Live said no.") }
        return r
    }
}

enum LiveSetup {
    static let restart = "Quit Ableton Live and open it again, once. Then try again."
    static let pick = "In Live, open Settings › Link, Tempo & MIDI (Preferences › Link MIDI in Live 10). In the first empty Control Surface menu pick BeatKey. Set its Input and Output to Beat Key. Then try again."

    static func silent(pid: pid_t) -> String {
        let fresh = libraries().contains { installIfNeeded(in: $0) }
        guard !fresh, let opened = NSRunningApplication(processIdentifier: pid)?.launchDate else { return restart }
        return silent(liveOpened: opened, installed: newestInstall())
    }

    static func silent(liveOpened: Date, installed: Date?) -> String {
        guard let installed, installed < liveOpened else { return restart }
        return pick
    }

    static func prepare() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let found = libraries()
        guard !found.isEmpty else { return }
        for library in found where !isPrivate(library, home: home) { installIfNeeded(in: library) }
        MidiOut.shared.start()
    }

    static func isPrivate(_ url: URL, home: URL) -> Bool {
        ["Desktop", "Documents", "Downloads"].contains { url.path.hasPrefix(home.appendingPathComponent($0).path + "/") }
    }

    static func libraries(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [URL] {
        let prefs = home.appendingPathComponent("Library/Preferences/Ableton", isDirectory: true)
        let folders = (try? FileManager.default.contentsOfDirectory(at: prefs, includingPropertiesForKeys: nil)) ?? []
        let named = folders.compactMap { try? String(contentsOf: $0.appendingPathComponent("Library.cfg"), encoding: .utf8) }.compactMap(library(inConfig:))
        var out: [URL] = []
        for url in named + [AbletonDriver().userLibrary] {
            var isFolder: ObjCBool = false
            let known = out.contains { $0.standardizedFileURL.path == url.standardizedFileURL.path }
            if !known, FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), isFolder.boolValue { out.append(url) }
        }
        return out
    }

    static func library(inConfig text: String) -> URL? {
        guard let block = text.range(of: "<UserLibrary>").map({ text[$0.upperBound...].prefix(600) }) else { return nil }
        func value(_ tag: String) -> String? {
            block.range(of: "<\(tag) Value=\"").map { block[$0.upperBound...].prefix { $0 != "\"" } }
                .map { $0.replacingOccurrences(of: "&amp;", with: "&") }
        }
        guard let path = value("ProjectPath"), path.hasPrefix("/"), let name = value("ProjectName"), !name.isEmpty else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent(name, isDirectory: true)
    }

    @discardableResult
    static func installIfNeeded(in library: URL, script: String? = DAWFiles.script("BeatKeyAbleton", ext: "py")) -> Bool {
        let driver = AbletonDriver(userLibrary: library)
        guard let wanted = script else { AppLog.log("chord in: the Live script is missing from Beat Key"); return false }
        if (try? String(contentsOf: driver.installedScript, encoding: .utf8)) == wanted { return false }
        do {
            try DAWFiles.write(wanted, to: driver.installedScript)
            AppLog.log("chord in: Live script \(LiveScript.version) installed")
            return true
        } catch {
            AppLog.log("chord in: Live script could not be installed: \(error.localizedDescription)")
            return false
        }
    }

    private static func newestInstall() -> Date? {
        libraries().compactMap { try? FileManager.default.attributesOfItem(atPath: AbletonDriver(userLibrary: $0).installedScript.path)[.modificationDate] as? Date }.max()
    }
}
