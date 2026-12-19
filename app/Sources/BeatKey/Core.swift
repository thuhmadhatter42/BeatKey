import CBeatKey
import Foundation

// The analysis core (core/, beatkey.h) inside the app (plug-in plan step 19). The app and the
// plug-ins read audio with ONE engine: files go through bk_analyze_buffer / bk_analyze_midi here,
// Listen through bk_analyzer_* (CoreLive.swift). The Python analyzer (bpm.py, essentia, numpy) is
// gone from the app, and with the download in Swift (Downloader.swift) the app ships no Python.

/// Bring-up: the core's log lines into beatkey.log, the tempo weights loaded once per process.
enum Core {
    /// The one refusal for a damaged install (no or bad weights), word for word what the app showed
    /// before (bpm.py's ANALYZER_INCOMPLETE): files show it as the error, Listen as its error line.
    static let incomplete = "The analyzer is incomplete. Run Doctor."
    static let weightsName = "deeptemp-k16-3.bkw"

    /// The weights file: Contents/Resources in the app; BEATKEY_CORE_WEIGHTS for a debug run
    /// (`swift run`) and tests, which have no bundle.
    static func weightsURL(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let o = env["BEATKEY_CORE_WEIGHTS"], !o.isEmpty { return URL(fileURLWithPath: o) }
        return (Bundle.main.resourceURL ?? URL(fileURLWithPath: "/")).appendingPathComponent(weightsName)
    }

    private static let lock = NSLock()
    private static var loaded = false
    private static var sinkSet = false

    /// The core logs through AppLog ("[Core] core <area>: <message>" in beatkey.log), never its own
    /// plugin.log, from the first call on.
    static func routeLog() {
        lock.lock(); defer { lock.unlock() }
        guard !sinkSet else { return }
        sinkSet = true
        bk_log_set_sink({ area, message, _ in
            let a = area.map { String(cString: $0) } ?? "-"
            let m = message.map { String(cString: $0) } ?? ""
            AppLog.log("core \(a): \(m)")
        }, nil)
    }

    /// nil = ready. Otherwise the core's own sentence (also in the log). A failed load is tried
    /// again on the next call (the user may have reinstalled), a good one never repeats.
    @discardableResult
    static func load(_ url: URL = Core.weightsURL()) -> String? {
        routeLog()
        lock.lock(); defer { lock.unlock() }
        if loaded { return nil }
        var err = [CChar](repeating: 0, count: 512)
        let rc = bk_load_weights(url.path, &err, err.count)
        if rc == BK_OK {
            loaded = true
            AppLog.log("core: ready, Beat Key core \(String(cString: bk_version())), weights \(url.lastPathComponent)")
            return nil
        }
        let why = String(cString: err)
        AppLog.log("core: weights refused (\(rc)) from \(url.path): \(why)")
        return why.isEmpty ? "the weights did not load" : why
    }
}

extension KeyRanking {
    init?(_ r: bk_reading) {
        guard r.has_ranking != 0 else { return nil }
        let ranks = withUnsafeBytes(of: r.rank) { Array($0.bindMemory(to: Int8.self)) }
        let shares = withUnsafeBytes(of: r.share) { Array($0.bindMemory(to: Double.self)) }
        self.init(ranks: ranks, shares: shares)
    }
}

// MARK: one file

/// What reading one file came to.
enum FileReading {
    /// A reading (bpm nil = no tempo could be measured: the row shows the file unread).
    case reading(Result)
    /// The install is damaged (no weights): one error for the whole job, never a row per file.
    case incomplete(String)
}

/// Reads one file with the core: bpm.py analyze_full + app_run.py analyze_file, in-process.
///   audio  decoded by the bundled ffmpeg exactly as bpm.py's decode_ffmpeg did (mp3: the
///          fixed-point decoder, s16 / 32768; others: float), mixed to mono as essentia's
///          MonoMixer does, then bk_analyze_buffer at the file's own rate. The mono samples are
///          bit-identical to the ones the goldens were frozen from (CoreParityTests).
///   MIDI   bk_analyze_midi (midi_analyze.py).
struct FileReader {
    let binDir: URL
    var weights: URL = Core.weightsURL()

    static let midiExtensions: Set<String> = ["mid", "midi"]

    func read(_ file: URL) -> FileReading {
        if let why = Core.load(weights) {
            AppLog.log("analysis refused for \(file.lastPathComponent): \(why)")
            return .incomplete(Core.incomplete)
        }
        let name = file.lastPathComponent
        var r: bk_reading
        do {
            r = try FileReader.midiExtensions.contains(file.pathExtension.lowercased())
                ? readMidi(file) : readAudio(file)
        } catch {
            AppLog.log("analysis: no reading for \(name): \(error)")
            return .reading(FileReader.unread(file))
        }
        // TempoCNN gives 0 for a clip under ~12 s: no reading, never "(0.0 BPM ...)" (bpm.py exit 1)
        guard r.has_bpm != 0, r.bpm > 0 else {
            AppLog.log("analysis: could not measure a tempo for \(name) (the clip may be too short)")
            return .reading(FileReader.unread(file))
        }
        return .reading(FileReader.result(r, file: file, midi: FileReader.midiExtensions.contains(file.pathExtension.lowercased())))
    }

    /// A row with no reading; "permission" when macOS refuses to let Beat Key read the file.
    static func unread(_ file: URL) -> Result {
        Result(file: file.resolvingSymlinksInPath(), name: file.lastPathComponent, bpm: nil, keys: [],
               readError: permissionRefused(file) ? "permission" : nil, tagged: FileTag.isTagged(file.lastPathComponent))
    }

    static func permissionRefused(_ file: URL) -> Bool {
        let fd = open(file.path, O_RDONLY)
        if fd >= 0 { close(fd); return false }
        if errno == EPERM || errno == EACCES {
            AppLog.log("macOS refused to let Beat Key read \(file.lastPathComponent) (permission)")
            return true
        }
        return false
    }

    /// The row app_run.py made from bpm.py's lines: BPM as bpm.py printed it ("128.0"), keys as
    /// whole percentages (Python's round: half to even), the extras only with a BPM.
    static func result(_ r: bk_reading, file: URL, midi: Bool) -> Result {
        var keys: [(String, Int)] = []
        withUnsafeBytes(of: r.keys) { raw in
            for k in raw.bindMemory(to: bk_key.self) {
                let name = withUnsafeBytes(of: k.name) { String(decoding: $0.prefix(while: { $0 != 0 }), as: UTF8.self) }
                keys.append((name, Int(k.percent.rounded(.toNearestOrEven))))
            }
        }
        let chroma: [Double]? = midi ? nil : withUnsafeBytes(of: r.chroma) { Array($0.bindMemory(to: Double.self)) }
        return Result(file: file.resolvingSymlinksInPath(), name: file.lastPathComponent, bpm: "\(r.bpm)", keys: keys,
                      bpmExact: r.has_bpm_exact != 0 ? r.bpm_exact : nil,
                      tuningCents: r.has_tuning != 0 ? r.tuning_cents : nil,
                      chroma: chroma, tagged: FileTag.isTagged(file.lastPathComponent), ranking: KeyRanking(r))
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    func readMidi(_ file: URL) throws -> bk_reading {
        let data = try Data(contentsOf: file)
        var r = bk_reading()
        var err = [CChar](repeating: 0, count: 512)
        let rc = data.withUnsafeBytes { buf in
            bk_analyze_midi(buf.bindMemory(to: UInt8.self).baseAddress, buf.count, &r, &err, err.count)
        }
        guard rc == BK_OK else { throw Failure(description: String(cString: err)) }
        return r
    }

    func readAudio(_ file: URL) throws -> bk_reading {
        let (mono, rate) = try decode(file)
        var r = bk_reading()
        var err = [CChar](repeating: 0, count: 512)
        let rc = mono.withUnsafeBufferPointer { bk_analyze_buffer($0.baseAddress, $0.count, rate, &r, &err, err.count) }
        guard rc == BK_OK else { throw Failure(description: "core \(rc): \(String(cString: err))") }
        return r
    }

    // MARK: decoding (bpm.py decode_ffmpeg + essentia MonoMixer)
    //
    // Memory (app-release Someday "Core decodes whole files to RAM", measured 2026-12-06 by reading this path):
    // a 2-hour stereo file at 48 kHz is 48000 x 2 ch x 4 bytes x 7200 s = 2.76 GB of f32le from ffmpeg. Decoded
    // whole, that was held three times at once: the raw Data (2.76 GB), the interleaved [Float] (2.76 GB) and
    // the mono [Float] (1.38 GB), about 6.9 GB. Now ffmpeg's output is read in 1 MB pieces and mixed to mono as
    // it arrives (MonoMixer), so decoding holds the mono signal (1.38 GB, reserved once from ffprobe's
    // duration) plus one piece. The floor that remains is the core's: bk_analyze_buffer reads the whole clip,
    // as bpm.py did (key and tempo are measured over the whole file), and resamples it to 44.1 kHz (1.27 GB)
    // and 11.025 kHz (0.32 GB) beside the mono input: about 3 GB at the peak for that file, 0.4 GB for a
    // 4-minute song. Going lower needs a streaming whole-file API in the core, which is a design change.

    /// (mono float32 at the file's own rate, that rate).
    func decode(_ file: URL) throws -> ([Float], Double) {
        let ffprobe = binDir.appendingPathComponent("ffprobe"), ffmpeg = binDir.appendingPathComponent("ffmpeg")
        let probe = try FileReader.run(ffprobe, ["-v", "error", "-select_streams", "a:0", "-show_entries",
                                                 "stream=codec_name,sample_rate,channels:format=duration", "-of", "json", file.path])
        guard let obj = try? JSONSerialization.jsonObject(with: probe) as? [String: Any],
              let stream = (obj["streams"] as? [[String: Any]])?.first,
              let sr = Int("\(stream["sample_rate"] ?? "")"), let ch = (stream["channels"] as? NSNumber)?.intValue, ch > 0
        else { throw Failure(description: "ffprobe found no audio stream") }
        let nch = min(ch, 2)
        let mp3 = (stream["codec_name"] as? String) == "mp3"
        var args = ["-nostdin", "-v", "error"]
        if mp3 { args += ["-c:a", "mp3"] }
        args += ["-i", file.path, "-map", "0:a:0", "-ac", String(nch), "-f", mp3 ? "s16le" : "f32le",
                 "-c:a", mp3 ? "pcm_s16le" : "pcm_f32le", "-"]
        var mixer = MonoMixer(channels: nch, s16: mp3)
        // one allocation for the mono signal when the length is known (a growing array would copy it as it doubles)
        if let d = Double("\((obj["format"] as? [String: Any])?["duration"] ?? "")"), d.isFinite, d > 0 {
            mixer.reserve(frames: Int(d * Double(sr)) + sr)
        }
        try FileReader.stream(ffmpeg, args) { mixer.add($0) }
        return (try mixer.finish(), Double(sr))
    }

    /// Interleaved PCM -> mono, fed in pieces of any size (a piece may split a sample or a frame): s16 / 32768
    /// in float32 (numpy's astype + divide), then MonoMixer: one channel as it is, two = 0.5 * (L + R).
    struct MonoMixer {
        let channels: Int
        let s16: Bool
        private(set) var mono: [Float] = []
        /// Bytes of a frame that has not fully arrived yet.
        private var pending = Data()

        init(channels: Int, s16: Bool) { self.channels = channels; self.s16 = s16 }

        mutating func reserve(frames: Int) { mono.reserveCapacity(frames) }

        mutating func add(_ piece: Data) {
            let frameBytes = (s16 ? 2 : 4) * channels
            var data = piece
            if !pending.isEmpty { pending.append(piece); data = pending; pending = Data() }
            let whole = data.count - data.count % frameBytes
            if whole < data.count { pending = data.subdata(in: (data.startIndex + whole)..<data.endIndex) }
            guard whole > 0 else { return }
            let s16 = self.s16, nch = channels
            data.withUnsafeBytes { buf in
                func sample(_ i: Int) -> Float {
                    if s16 { return Float(Int16(littleEndian: buf.loadUnaligned(fromByteOffset: i * 2, as: Int16.self))) / Float(32768) }
                    return Float(bitPattern: UInt32(littleEndian: buf.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self)))
                }
                for f in 0..<(whole / frameBytes) {
                    mono.append(nch == 1 ? sample(f) : 0.5 * (sample(2 * f) + sample(2 * f + 1)))
                }
            }
        }

        /// The mono signal; a piece of a sample or of a frame left over is refused.
        mutating func finish() throws -> [Float] {
            let width = s16 ? 2 : 4
            if pending.count % width != 0 { throw Failure(description: "ffmpeg gave a partial sample") }
            if !pending.isEmpty { throw Failure(description: "ffmpeg gave a partial frame") }
            return mono
        }
    }

    /// Runs a tool, returns its stdout; a non-zero exit throws with the tail of its stderr.
    static func run(_ exe: URL, _ args: [String]) throws -> Data {
        var all = Data()
        try stream(exe, args) { all.append($0) }
        return all
    }

    /// Runs a tool, handing its stdout over in pieces of up to 1 MB as they come (never all of it at once);
    /// a non-zero exit throws with the tail of its stderr.
    static func stream(_ exe: URL, _ args: [String], _ piece: (Data) -> Void) throws {
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { throw Failure(description: "\(exe.lastPathComponent) could not start: \(error)") }
        var errData = Data()
        let g = DispatchGroup()
        g.enter()
        DispatchQueue.global(qos: .utility).async { errData = err.fileHandleForReading.readDataToEndOfFile(); g.leave() }
        var readError: Error?
        while true {
            let d: Data?
            do { d = try out.fileHandleForReading.read(upToCount: 1 << 20) } catch { readError = error; break }
            guard let d, !d.isEmpty else { break }
            piece(d)
        }
        if readError != nil { p.terminate() }
        g.wait()
        p.waitUntilExit()
        if let readError { throw Failure(description: "reading \(exe.lastPathComponent)'s output failed: \(readError)") }
        guard p.terminationReason == .exit, p.terminationStatus == 0 else {
            let tail = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines).suffix(300)
            throw Failure(description: "\(exe.lastPathComponent) exit \(p.terminationStatus): \(tail)")
        }
    }
}
