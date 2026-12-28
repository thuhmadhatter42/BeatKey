import CBeatKey
import Foundation

// Listen on the core (plan step 19): the capture's 44.1 kHz mono samples go into a bk_analyzer's
// ring (the same live path the plug-ins use: LiveAnalyzer, BoundaryDetector, one worker thread),
// and the analyzer's snapshots come back as the stream lines the controller reads, the ones
// `bpm.py --stream` printed: ready, reading, reset, boundary, silence, sound, error. Nothing is
// written to disk.

/// The newest snapshot against the one before it -> the stream's lines, in the order bpm.py
/// printed them for the same audio (silence / sound, a song's last reading, the new song, the new
/// song's reading). A reader that polls more slowly than the readings come sees only the newest
/// one, as `bpm.py --stream` printed only the newest of a backlog. Pure.
struct SnapshotLines {
    private(set) var last = bk_snapshot()

    init() { last.level_db = -120 }

    mutating func next(_ s: bk_snapshot) -> [String] {
        defer { last = s }
        guard s.seq != last.seq else { return [] }
        var out: [String] = []
        if s.silent != 0 && last.silent == 0 {
            out.append(SnapshotLines.json(["event": "silence", "db": s.silence_db]))
        } else if s.silent == 0 && last.silent != 0 {
            out.append(SnapshotLines.json(["event": "sound", "db": (s.level_db * 10).rounded() / 10, "after": s.sound_after]))
        }
        let newSong = s.song > last.song
        let heard = s.readings > last.readings
        let revoted = !heard && !newSong && s.reading_song == s.song && s.reading.ruled_out != last.reading.ruled_out
        let newReading = (heard || revoted) && s.has_reading != 0
        if newReading && newSong && s.reading_song < s.song { out.append(SnapshotLines.reading(s.reading)) }
        if newSong {
            switch s.song_why {
            case Int32(BK_SONG_SILENCE): out.append(SnapshotLines.json(["event": "reset"]))
            case Int32(BK_SONG_AUDIO): out.append(SnapshotLines.json(["event": "boundary", "reason": "audio"]))
            default: out.append(SnapshotLines.json(["event": "boundary", "reason": "title"]))
            }
        }
        if newReading && !(newSong && s.reading_song < s.song) { out.append(SnapshotLines.reading(s.reading, revote: revoted)) }
        if s.error != 0 && last.error == 0 {
            out.append(SnapshotLines.json(["event": "error", "message": "The analyzer stopped."]))
        }
        return out
    }

    static func reading(_ r: bk_reading, revote: Bool = false) -> String {
        var keys: [[Any]] = []
        withUnsafeBytes(of: r.keys) { raw in
            for k in raw.bindMemory(to: bk_key.self) {
                let name = withUnsafeBytes(of: k.name) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
                keys.append([name, Int(k.percent.rounded(.toNearestOrEven))])
            }
        }
        let chroma = withUnsafeBytes(of: r.chroma) { Array($0.bindMemory(to: Double.self)) }
        let ranking: Any = KeyRanking(r)?.json ?? NSNull()
        return json(["event": "reading", "keys": keys, "ranking": ranking, "secs": r.secs, "chroma": chroma,
                     "bpm": r.has_bpm != 0 ? "\(r.bpm)" : NSNull(),
                     "bpm_exact": r.has_bpm_exact != 0 ? r.bpm_exact : NSNull(),
                     "tuning_cents": r.has_tuning != 0 ? r.tuning_cents : NSNull(),
                     "ruled_out": r.ruled_out, "revote": revote])
    }

    /// One stream line as JSON. A value JSON cannot hold (NaN, infinity) makes JSONSerialization
    /// raise an Objective-C exception that `try?` does not catch, so the object is checked first; a
    /// line that cannot be written is said in beatkey.log and becomes "{}".
    static func json(_ obj: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(obj),
              let d = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]) else {
            AppLog.log("listen: a stream line could not be written as JSON (a value is not a finite number): \(obj)")
            return "{}"
        }
        return String(decoding: d, as: UTF8.self)
    }
}

final class CoreLive: LivePipe, SongSignal {
    static let sampleRate = 44100

    private let queue = DispatchQueue(label: "com.jshriver.beatkey.live-core", qos: .userInitiated)
    private var analyzer: OpaquePointer?
    private var wake: Unmanaged<Wake>?
    private var lines = SnapshotLines()
    private var closed = false
    private var refusedPushes = 0
    private let onLine: (String) -> Void

    /// The app's launcher: the core needs no process, no runtime, no Python.
    static func launcher(weights: URL = Core.weightsURL()) -> LiveLauncher {
        return { gap, onLine, _ in CoreLive(gap: gap, onLine: onLine, weights: weights) }
    }

    /// `gap` = Listen's setting: seconds of silence that mean a new song (bpm.py --gap).
    init(gap: Double, onLine: @escaping (String) -> Void, weights: URL = Core.weightsURL()) {
        self.onLine = onLine
        queue.async { self.open(gap: gap, weights: weights) }
    }

    private func open(gap: Double, weights: URL) {
        if Core.load(weights) != nil {
            onLine(SnapshotLines.json(["event": "error", "message": Core.incomplete]))
            closed = true
            return
        }
        var cfg = bk_analyzer_config()
        cfg.sample_rate = Double(CoreLive.sampleRate)
        var err = [CChar](repeating: 0, count: 512)
        let a: OpaquePointer? = "Beat Key".withCString { host in
            "app".withCString { fmt in
                cfg.host = host
                cfg.format = fmt
                return bk_analyzer_create(&cfg, &err, err.count)
            }
        }
        guard let made = a else {
            let why = String(cString: err)
            AppLog.log("listen: the analyzer would not start: \(why)")
            onLine(SnapshotLines.json(["event": "error", "message": why.isEmpty ? Core.incomplete : why]))
            closed = true
            return
        }
        analyzer = made
        if bk_analyzer_set_silence_gap(made, gap) != BK_OK {
            AppLog.log("listen: the silence setting \(gap) s was refused by the analyzer; it keeps 3 s")
        }
        onLine(SnapshotLines.json(["event": "ready"]))
        let w = Unmanaged.passRetained(Wake(self))
        wake = w
        bk_analyzer_set_listener(made, { ctx in
            guard let ctx = ctx else { return }
            Unmanaged<Wake>.fromOpaque(ctx).takeUnretainedValue().published()
        }, w.toOpaque())
    }

    final class Wake {
        weak var owner: CoreLive?
        init(_ owner: CoreLive) { self.owner = owner }
        func published() {
            guard let o = owner else { return }
            o.queue.async { [weak o] in o?.poll() }
        }
    }

    private func poll() {
        guard let a = analyzer, !closed else { return }
        var s = bk_snapshot()
        bk_analyzer_snapshot(a, &s)
        for l in lines.next(s) { onLine(l) }
    }

    func write(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        queue.async { [self] in
            guard let a = analyzer, !closed else { return }
            let taken = samples.withUnsafeBufferPointer { bk_analyzer_push(a, $0.baseAddress, $0.count) }
            // the core counts and logs what its ring could not take; say it here once too
            if taken < samples.count, refusedPushes == 0 {
                refusedPushes += 1
                AppLog.log("listen: the analyzer's ring was full, \(samples.count - taken) samples dropped (the core's log has the count)")
            }
        }
    }

    func newSong() {
        queue.async { [self] in if let a = analyzer, !closed { bk_analyzer_new_song(a) } }
    }

    func setRuledOut(_ mask: UInt32) {
        queue.async { [self] in
            if let a = analyzer, !closed, bk_analyzer_set_ruled_out(a, mask) != BK_OK {
                AppLog.log("ERROR ruleout: the analyzer refused mask \(String(mask, radix: 16)); it keeps voting on the keys it had")
            }
        }
    }

    func close() {
        queue.async { [self] in
            guard !closed else { return }
            closed = true
            if let a = analyzer { bk_analyzer_destroy(a) }
            analyzer = nil
            wake?.release()
            wake = nil
        }
    }

    deinit {
        if let a = analyzer, !closed { bk_analyzer_destroy(a) }
        wake?.release()
    }
}
