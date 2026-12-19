import AppKit
import Foundation

struct LiveBoundary: Equatable {
    enum Reason: String {
        case audio
        case title
    }
    let reason: Reason
    var title: String? = nil

    init(json obj: [String: Any]) {
        reason = Reason(rawValue: (obj["reason"] as? String) ?? "") ?? .audio
        title = nil
    }

    init(reason: Reason, title: String? = nil) {
        self.reason = reason
        self.title = title
    }
}

protocol SongSignal: AnyObject {
    func newSong()
}



struct SongLog {
    static let minSecs: TimeInterval = 15

    private(set) var title: String?
    private(set) var started: Date
    private(set) var best: Result?
    private(set) var wasGreen = false
    private(set) var lastSecs: Double = 0

    init(title: String? = nil, started: Date) {
        self.title = title
        self.started = started
    }

    mutating func name(_ t: String) { title = t }

    mutating func feed(_ r: Result, secs: Double) {
        lastSecs = max(lastSecs, secs)
        let green = Lamp.of(r) == .locked
        if green || !wasGreen { best = r }
        if green { wasGreen = true }
    }

    func entry() -> Result? {
        guard let r = best, wasGreen || lastSecs >= SongLog.minSecs,
              r.bpm != nil || !r.keys.isEmpty else { return nil }
        return Result(file: SongLog.file(started), name: displayName, bpm: r.bpm, keys: r.keys,
                      bpmExact: r.bpmExact, tuningCents: r.tuningCents, chroma: r.chroma, ranking: r.ranking)
    }

    var displayName: String {
        if let t = title, !t.isEmpty { return t }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "h:mm a"
        return "Live \(f.string(from: started))"
    }

    static func file(_ started: Date) -> URL {
        URL(fileURLWithPath: "/live/\(Int(started.timeIntervalSince1970 * 1000))")
    }
}


final class SongTracker: ObservableObject {
    @Published private(set) var lastBoundary: LiveBoundary?
    @Published private(set) var title: String?
    var recents: RecentStore?

    static let titleJoinWindow: TimeInterval = 10

    private(set) var song: SongLog?
    private weak var signal: SongSignal?
    private var watcher: NowPlayingWatching?
    private let makeWatcher: () -> NowPlayingWatching?
    private let now: () -> Date
    private var lastAudioBoundary: Date?
    private(set) var awaitingFlush = false
    private var buttonFlush = false
    private var analyzerReady = false

    init(makeWatcher: @escaping () -> NowPlayingWatching?,
         now: @escaping () -> Date = Date.init) {
        self.makeWatcher = makeWatcher
        self.now = now
    }

    func begin(signal: SongSignal?) {
        self.signal = signal
        song = SongLog(started: now())
        lastBoundary = nil
        title = nil
        awaitingFlush = false
        buttonFlush = false
        analyzerReady = false
        lastAudioBoundary = nil
        let w = makeWatcher()
        watcher = w
        w?.start(onChange: { [weak self] t in self?.titleChanged(t) })
        askName()
    }

    func end() {
        watcher?.stop()
        watcher = nil
        close()
        song = nil
        signal = nil
        title = nil
        awaitingFlush = false
        buttonFlush = false
    }

    func newSong() -> Bool {
        guard song != nil else { return false }
        close()
        song = SongLog(started: now())
        title = nil
        lastAudioBoundary = nil
        guard let s = signal, analyzerReady else { return false }
        awaitingFlush = true
        buttonFlush = true
        s.newSong()
        return true
    }

    @discardableResult
    func observe(_ e: LiveEvent) -> Bool {
        guard song != nil else { return false }
        switch e {
        case .reading(let r):
            guard !awaitingFlush else { return buttonFlush }
            if let s = song { song?.feed(r, secs: now().timeIntervalSince(s.started)) }
        case .reset:
            awaitingFlush = false; buttonFlush = false
            close()
            song = SongLog(started: now())
            title = nil
            askName()
        case .boundary(let b):
            if b.reason == .title && awaitingFlush {
                awaitingFlush = false
                if buttonFlush { buttonFlush = false; return true }
                lastBoundary = LiveBoundary(reason: .title, title: title)
                return false
            }
            awaitingFlush = false; buttonFlush = false
            close()
            song = SongLog(started: now())
            if b.reason == .audio { lastAudioBoundary = now() }
            lastBoundary = LiveBoundary(reason: b.reason, title: nil)
            title = nil
            if b.reason == .audio { askName() }
        case .ready:
            analyzerReady = true
        case .error, .silence, .sound:
            break
        }
        return false
    }

    private func askName() {
        guard let w = watcher, let started = song?.started else { return }
        w.ask { [weak self] t in
            guard let t = t else { return }
            self?.name(t, songStarted: started)
        }
    }

    func name(_ t: String, songStarted: Date) {
        guard let s = song, s.started == songStarted, s.title == nil else { return }
        song?.name(t)
        title = t
        if let b = lastBoundary, b.reason == .audio, b.title == nil { lastBoundary = LiveBoundary(reason: .audio, title: t) }
    }

    func titleChanged(_ t: String) {
        guard song != nil else { return }
        if let a = lastAudioBoundary, now().timeIntervalSince(a) < SongTracker.titleJoinWindow, song?.title == nil {
            song?.name(t)
            title = t
            lastBoundary = LiveBoundary(reason: .audio, title: t)
            lastAudioBoundary = nil
            return
        }
        close()
        song = SongLog(title: t, started: now())
        title = t
        lastAudioBoundary = nil
        if let s = signal, analyzerReady {
            awaitingFlush = true
            s.newSong()
        } else {
            lastBoundary = LiveBoundary(reason: .title, title: t)
        }
    }

    private func close() {
        if let r = song?.entry() { recents?.record(r, now: song?.started ?? now()) }
    }
}


protocol NowPlayingWatching: AnyObject {
    func start(onChange: @escaping (String) -> Void)
    func ask(_ answer: @escaping (String?) -> Void)
    func stop()
}

struct NowPlayingEntry: Equatable {
    let key: String
    let identity: String
    let title: String
}

struct TitleTracker {
    private var seen: [String: String] = [:]

    mutating func update(_ entries: [NowPlayingEntry]) -> String? {
        var changed: String?
        for e in entries {
            if let old = seen[e.key], old != e.identity, changed == nil || e.key == "spotify" {
                changed = e.title
            }
            seen[e.key] = e.identity
        }
        return changed
    }

    static func current(_ entries: [NowPlayingEntry]) -> String? {
        if let s = entries.first(where: { $0.key == "spotify" }) { return s.title }
        let tabs = entries.filter { $0.key != "spotify" }
        return tabs.count == 1 ? tabs[0].title : nil
    }

    static func cleanTabTitle(_ s: String) -> String {
        var t = s.trimmingCharacters(in: .whitespaces)
        if let r = t.range(of: #"^\(\d+\)\s*"#, options: .regularExpression) { t.removeSubrange(r) }
        for suffix in [" - YouTube Music", " - YouTube"] where t.hasSuffix(suffix) {
            t.removeLast(suffix.count)
            break
        }
        return t.trimmingCharacters(in: .whitespaces)
    }

    static func parse(_ out: String, prefix: String) -> [NowPlayingEntry] {
        out.split(whereSeparator: { $0 == "\n" || $0 == "\r" }).compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3, !parts[2].isEmpty else { return nil }
            let title = cleanTabTitle(parts[2])
            guard !title.isEmpty, title != "YouTube", title != "YouTube Music" else { return nil }
            return NowPlayingEntry(key: "\(prefix):\(parts[0])", identity: title, title: title)
        }
    }
}

final class NowPlayingWatcher: NowPlayingWatching {
    static var inApp: Bool { Bundle.main.bundleIdentifier == "com.jshriver.beatkey" }

    static let browsers: [(id: String, prefix: String, script: String)] = [
        ("com.brave.Browser", "brave", chromiumScript("com.brave.Browser")),
        ("com.google.Chrome", "chrome", chromiumScript("com.google.Chrome")),
        ("com.apple.Safari", "safari", """
        set out to ""
        tell application id "com.apple.Safari"
            repeat with w in windows
                set i to 0
                repeat with t in tabs of w
                    set i to i + 1
                    set u to URL of t
                    if u is not missing value and (u contains "youtube.com/watch" or u contains "music.youtube.com") then
                        set out to out & (id of w) & "." & i & tab & "-" & tab & (name of t) & linefeed
                    end if
                end repeat
            end repeat
        end tell
        return out
        """),
    ]

    static func chromiumScript(_ id: String) -> String {
        """
        set out to ""
        tell application id "\(id)"
            repeat with w in windows
                repeat with t in tabs of w
                    set u to URL of t
                    if u contains "youtube.com/watch" or u contains "music.youtube.com" then
                        set out to out & (id of t) & tab & "-" & tab & (title of t) & linefeed
                    end if
                end repeat
            end repeat
        end tell
        return out
        """
    }

    private let queue = DispatchQueue(label: "com.jshriver.beatkey.now-playing")
    private var said = Set<String>()

    func start(onChange: @escaping (String) -> Void) {
        said = []
        SpotifyTrack.shared.onChange = onChange
    }

    func stop() {
        SpotifyTrack.shared.onChange = nil
    }

    func ask(_ answer: @escaping (String?) -> Void) {
        let known = SpotifyTrack.shared.playing.map { [$0] } ?? []
        let running = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier })
        queue.async {
            var failures: [(String, NSDictionary?)] = []
            let tabs = NowPlayingWatcher.askBrowsers(running: running) { failures.append(($0, $1)) }
            DispatchQueue.main.async {
                for (id, err) in failures { NowPlayingWatcher.noteFailure(id, err, said: &self.said) }
                answer(TitleTracker.current(known + tabs))
            }
        }
    }

    static func askBrowsers(running: Set<String>, failed: (String, NSDictionary?) -> Void) -> [NowPlayingEntry] {
        var out: [NowPlayingEntry] = []
        for p in browsers where running.contains(p.id) {
            if automationRefused(p.id) { failed(p.id, [NSAppleScript.errorNumber: -1743]); continue }
            var err: NSDictionary?
            guard let s = NSAppleScript(source: p.script) else { failed(p.id, nil); continue }
            let result = s.executeAndReturnError(&err)
            if let err { failed(p.id, err); continue }
            guard let text = result.stringValue else { continue }
            out += TitleTracker.parse(text, prefix: p.prefix)
        }
        return out
    }

    static func automationRefused(_ bundleID: String) -> Bool {
        var target = AEAddressDesc()
        let bytes = Array(bundleID.utf8)
        guard AECreateDesc(typeApplicationBundleID, bytes, bytes.count, &target) == noErr else { return false }
        defer { AEDisposeDesc(&target) }
        return AEDeterminePermissionToAutomateTarget(&target, typeWildCard, typeWildCard, false) == OSStatus(errAEEventNotPermitted)
    }

    static func noteFailure(_ id: String, _ err: NSDictionary?, said: inout Set<String>) {
        guard said.insert(id).inserted else { return }
        let n = err?[NSAppleScript.errorNumber] as? Int
        let msg = err?[NSAppleScript.errorMessage] as? String ?? (err == nil ? "the script did not compile" : "no message")
        let why = n == -1743 ? " (Automation refused: System Settings › Privacy & Security › Automation)" : ""
        AppLog.log("now playing: \(id) script failed\(n.map { " \($0)" } ?? ""): \(msg)\(why); no song titles from it until the next Listen")
    }
}

final class SpotifyTrack {
    static let shared = SpotifyTrack()
    static let note = Notification.Name("com.spotify.client.PlaybackStateChanged")

    private(set) var playing: NowPlayingEntry?
    var onChange: ((String) -> Void)?
    private var tracker = TitleTracker()
    private var observer: NSObjectProtocol?

    func listen() {
        guard observer == nil else { return }
        observer = DistributedNotificationCenter.default().addObserver(forName: SpotifyTrack.note, object: nil, queue: .main) { [weak self] n in
            self?.heard(n.userInfo)
        }
    }

    func heard(_ info: [AnyHashable: Any]?) {
        playing = SpotifyTrack.entry(info)
        guard let e = playing, let changed = tracker.update([e]) else { return }
        onChange?(changed)
    }

    static func entry(_ info: [AnyHashable: Any]?) -> NowPlayingEntry? {
        guard let i = info, i["Player State"] as? String == "Playing",
              let id = i["Track ID"] as? String, let name = i["Name"] as? String, !name.isEmpty else { return nil }
        let artist = (i["Artist"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return NowPlayingEntry(key: "spotify", identity: id, title: artist.map { "\($0) - \(name)" } ?? name)
    }
}
