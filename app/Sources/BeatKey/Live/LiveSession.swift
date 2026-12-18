import AppKit
import Foundation

// Live listening (plan §3): the mic / an input device / system audio, read as it plays.
// Audio goes from the capture straight into the analysis core (CoreLive.swift, the plug-ins' live
// path); nothing is ever written to disk. It answers with a reading every 2 s, as stream lines.

/// One line of the live stream (CoreLive: the lines `bpm.py --stream` printed).
enum LiveEvent: Equatable {
    case ready
    case reading(Result)
    /// A silence longer than the gap: a new song starts over.
    case reset
    /// A new song with no pause (SongBoundary.swift): the analyzer has flushed, start over.
    case boundary(LiveBoundary)
    /// The analyzer's silence rule tripped (`gap` s under its line); db = the level it measured.
    /// The one judge of silence: the LCD's NO SOUND goes up on this and nothing else.
    case silence(db: Double)
    /// Sound again after a `silence`; after = s of silence it ended. NO SOUND clears.
    case sound(db: Double, after: Double)
    case error(String)

    /// `song` = the identity of the song being heard when this line arrives (LiveSession.songFile):
    /// a reading carries it as its file, so each song's readings are told apart from the next's.
    static func parse(line: String, song: URL) -> LiveEvent? {
        guard let data = line.data(using: .utf8),
              let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let kind = obj["event"] as? String else { return nil }
        switch kind {
        case "ready": return .ready
        case "reset": return .reset
        case "boundary": return .boundary(LiveBoundary(json: obj))
        case "silence": return (obj["db"] as? Double).map { .silence(db: $0) }
        case "sound":
            guard let db = obj["db"] as? Double, let after = obj["after"] as? Double else { return nil }
            return .sound(db: db, after: after)
        case "error": return .error((obj["message"] as? String) ?? "The analyzer stopped.")
        case "reading":
            // keys, bpm, bpm_exact, tuning_cents (null under 50 %), chroma: the same parser as files.
            // "LIVE" is the label (the DAW track's and the MIDI file's name), not the identity.
            return Event.reading(obj, file: song, name: "LIVE").map { .reading($0) }
        default: return nil
        }
    }
}

enum LiveState: Equatable {
    case off
    /// Capture and analyzer starting, or running with nothing to say yet (or again, after a gap).
    case listening
    /// A reading: amber when unsure, green when the key is confident (Lamp.of). Never frozen: the next
    /// reading replaces it (J, 2026-11-01: songs change every two minutes); Hold is the button that stays put.
    case reading(Result)
    case failed(String)
    case held(Result)

    var isActive: Bool {
        switch self {
        case .listening, .reading: return true
        case .off, .failed, .held: return false
        }
    }

    var result: Result? {
        switch self {
        case .reading(let r), .held(let r): return r
        default: return nil
        }
    }

    /// The lamp: the display colour while listening, then display colour / green with the key's confidence.
    var lamp: Lamp? {
        switch self {
        case .listening: return .listening
        case .reading(let r), .held(let r): return Lamp.of(r.keys) ?? .listening
        case .off, .failed: return nil
        }
    }

    /// The lamp's caption.
    func status(source: String, held: Bool = false) -> String? {
        let base: String?
        switch self {
        case .listening: base = "LISTENING · \(source.uppercased())"
        case .reading(let r), .held(let r): base = Faceplate.confidenceLine(r.keys) ?? "LISTENING · \(source.uppercased())"
        case .off, .failed: base = nil
        }
        guard held, let b = base, result != nil else { return base }
        return "HELD · " + b
    }
}

/// The readings as they come in: always following the audio, and start over after a gap or a boundary.
/// Pure logic.
struct LiveSession {

    /// The song being heard: a new number at every `begin` (Listen started, New Song, a gap, a
    /// boundary). Every reading heard in it carries `songFile` as its file, so whatever was set
    /// for one reading (a picked key: KeyChoice.matches; the keyboard's root: PlayState.show)
    /// belongs to that song and no other, and the tempo factor follows it (FaceplateModel.follow).
    private(set) var song = 0
    /// What began or ended the song, for the log: "listen started", "new song", "gap reset", ...
    private(set) var songWhy = ""

    /// Song `n`'s identity, "/live-song-n": its folder is "/" (what the MIDI panel opens, the file
    /// line's folder), as before songs had one.
    static func songFile(_ n: Int) -> URL { URL(fileURLWithPath: "/live-song-\(n)") }
    var songFile: URL { LiveSession.songFile(song) }
    /// The song on show while listening; nil = off or failed.
    var hearing: URL? { current.isActive ? songFile : nil }

    /// What the audio says right now (it keeps following while Hold is on).
    private(set) var current: LiveState = .off
    private var frozen: Result?
    private var steady = TempoSteady()

    var state: LiveState { frozen.map { current.isActive ? .reading($0) : .held($0) } ?? current }
    var heldNote: String? {
        guard let f = frozen else { return nil }
        if case .failed(let m) = current { return m }
        guard let now = current.result?.keys.first?.0, let was = f.keys.first?.0, now != was else { return nil }
        return "HELD · NOW HEARING \(now)"
    }
    var isHeld: Bool { frozen != nil }
    /// Hold can go on only with a reading to hold.
    var canHold: Bool { frozen != nil || current.result != nil }

    mutating func begin(why: String, releasingHold: Bool = false) {
        song += 1; songWhy = why
        steady.reset()
        current = .listening
        if releasingHold { frozen = nil }
    }
    mutating func end(why: String) { songWhy = why; current = .off }
    mutating func fail(_ message: String) {
        songWhy = "error: \(message)"
        current = .failed(message)
    }

    /// Hold on: freeze the reading on show. Hold off: jump to the current reading. False = nothing
    /// to hold (no reading yet, or not listening).
    @discardableResult
    mutating func setHold(_ on: Bool) -> Bool {
        if !on { frozen = nil; return true }
        if frozen == nil { frozen = current.result }
        return frozen != nil
    }

    @discardableResult
    mutating func toggleHold() -> Bool { setHold(!isHeld) }

    mutating func feed(_ e: LiveEvent) {
        guard current.isActive else { return }
        switch e {
        case .ready, .silence, .sound:   // the notice is the controller's, the reading stands
            break
        case .reset:
            begin(why: "gap reset")
        case .boundary(let b):
            begin(why: b.reason == .title ? "player title changed" : "audio boundary")
        case .error(let m):
            fail(m)
        case .reading(var r):
            r.bpmSteady = steady.feed(r.bpmExact)
            current = .reading(r)
        }
    }
}

extension Faceplate {
    static let liveRetryHint = "READING › START LISTENING TO TRY AGAIN"

    /// What the LCD shows while Listen is on (or just failed); nil = Listen is off, the engine's
    /// readout stands. `reference` = the A the tuning line is measured against (Settings), as for files.
    static func liveReadout(_ s: LiveState, source: String, factor: TempoFactor,
                            onCycleTempo: (() -> Void)? = nil, held: Bool = false,
                            reference: Double = Tuning.defaultReference, notice: String? = nil) -> Readout? {
        switch s {
        case .off:
            return nil
        case .failed(let m):
            return .error(m, download: false, hint: liveRetryHint)
        case .listening:
            let status = notice ?? s.status(source: source) ?? "LISTENING"
            guard let r = Result.keyOnly(SpellingSettings.shared.manualKey) else { return .listening(status: status) }
            return .result(r, page: nil, download: false,
                           options: ResultOptions(factor: factor, onCycleTempo: onCycleTempo, live: (.listening, status, source)))
        case .reading(let r), .held(let r):
            let opts = ResultOptions(factor: factor, tuning: Tuning.meter(r.tuningCents, reference: reference),
                                     onCycleTempo: onCycleTempo,
                                     live: (s.lamp ?? .listening, notice ?? s.status(source: source, held: held) ?? "", source))
            return .result(r.respelled(), page: nil, download: false, options: opts)
        }
    }
}

// MARK: settings

/// Where live audio comes from.
enum LiveSource: Equatable {
    /// Everything the Mac plays (ScreenCaptureKit, macOS 13+).
    case system
    /// An input device (nil uid = the system's default input). channel 0 = all channels mixed,
    /// n = channel n only.
    case input(uid: String?, channel: Int)
    /// Only one open app's sound (Input > Add App), by bundle id: the same ScreenCaptureKit
    /// capture as `.system` with its filter narrowed to that app (macOS 13+).
    case app(bundleID: String)

    static var systemAvailable: Bool {
        if #available(macOS 13.0, *) { return true }
        return false
    }

    static var defaultSource: LiveSource { systemAvailable ? .system : .input(uid: nil, channel: 0) }

    var stored: String {
        switch self {
        case .system: return "system"
        case .input(let uid, let ch): return "input:\(ch):\(uid ?? "")"
        case .app(let id): return "app:\(id)"
        }
    }

    static func from(stored s: String?) -> LiveSource? {
        guard let s = s else { return nil }
        if s == "system" { return .system }
        if s.hasPrefix("app:") {
            let id = String(s.dropFirst(4))
            return id.isEmpty ? nil : .app(bundleID: id)
        }
        let parts = s.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0] == "input", let ch = Int(parts[1]), ch >= 0 else { return nil }
        let uid = String(parts[2])
        return .input(uid: uid.isEmpty ? nil : uid, channel: ch)
    }
}

/// What Listen opens for the saved source: the source itself, or a refusal when it is not there (an
/// input device unplugged or renamed, a chosen app not open). Rigid bring-up (J 2026-12-06): a missing
/// source is never swapped for another one (the 2026-11-05 fallback to Mac audio is gone); Listen stays
/// dark with the error, and the saved choice is left alone so it works again once the source is back.
enum LiveSourcePlan: Equatable {
    case use(LiveSource)
    /// The saved source is not there: Listen does not start; `text` is the LCD's error.
    case missing(String)

    /// The same sentence InputCapture gives for the same condition (the device vanished between plan and open).
    static let inputMissingText = InputCapture.notConnectedText
    static let appMissingText = "THAT APP IS NOT OPEN · OPEN IT AND START LISTENING AGAIN"
    /// The chosen app quit mid-listen (SystemAudioCapture's drop); an input's is InputCapture.lostText.
    static let appLostText = "THAT APP QUIT · OPEN IT AND START LISTENING AGAIN"

    /// Pure: `connectedUIDs` = the input devices Core Audio lists right now, `runningAppIDs` = the
    /// bundle ids of the open apps.
    static func plan(saved: LiveSource, connectedUIDs: Set<String>, runningAppIDs: Set<String> = []) -> LiveSourcePlan {
        switch saved {
        case .input(let uid?, _) where !connectedUIDs.contains(uid): return .missing(inputMissingText)
        case .app(let id) where !runningAppIDs.contains(id): return .missing(appMissingText)
        default: return .use(saved)
        }
    }

    /// The LCD's error when `lost` drops out mid-listen for good.
    static func lostText(for lost: LiveSource) -> String {
        if case .app = lost { return appLostText }
        return InputCapture.lostText
    }
}

final class LiveSettings: ObservableObject {
    static let sourceKey = "liveSource"
    static let gapKey = "liveGapSeconds"
    static let songNamesKey = "liveSongNamesFromPlayers"
    static let gaps: [Double] = [2, 3, 5, 10]
    static let defaultGap = 3.0
    private let defaults: UserDefaults
    let systemAvailable: Bool

    @Published var source: LiveSource { didSet { defaults.set(source.stored, forKey: LiveSettings.sourceKey) } }
    /// Seconds of silence that mean a new song: everything heard is dropped and it starts over.
    @Published var gap: Double { didSet { defaults.set(gap, forKey: LiveSettings.gapKey) } }
    @Published var songNames: Bool {
        didSet {
            defaults.set(songNames, forKey: LiveSettings.songNamesKey)
            AppLog.log("listen: song names from Spotify and browser tabs \(songNames ? "on (macOS asks once per app, at the next Listen)" : "off")")
        }
    }

    init(defaults: UserDefaults = .standard, systemAvailable: Bool = LiveSource.systemAvailable) {
        self.defaults = defaults
        self.systemAvailable = systemAvailable
        var s = LiveSource.from(stored: defaults.string(forKey: LiveSettings.sourceKey))
            ?? (systemAvailable ? .system : .input(uid: nil, channel: 0))
        if !systemAvailable {   // macOS 12: no ScreenCaptureKit audio, so no Mac audio and no app
            switch s {
            case .system, .app: s = .input(uid: nil, channel: 0)
            case .input: break
            }
        }
        source = s
        // One rule for the gap: the picker's values. Anything else saved is refused, not clamped.
        let g = defaults.object(forKey: LiveSettings.gapKey) as? Double
        if let g, !LiveSettings.gaps.contains(g) {
            AppLog.log("listen: saved gap \(g.formatted()) s is not one of \(LiveSettings.gaps.map { $0.formatted() }) s; using \(LiveSettings.defaultGap.formatted()) s")
        }
        gap = g.flatMap { LiveSettings.gaps.contains($0) ? $0 : nil } ?? LiveSettings.defaultGap
        songNames = defaults.bool(forKey: LiveSettings.songNamesKey)
    }

    /// "System Audio", "MacBook Pro Microphone", "Scarlett 4i4 · Ch 3".
    func sourceName(devices: [InputDevice]) -> String { LiveSettings.name(of: source, devices: devices) }

    static func name(of source: LiveSource, devices: [InputDevice]) -> String {
        switch source {
        case .system: return "System Audio"
        case .input(let uid, let ch):
            let dev = uid.flatMap { u in devices.first { $0.uid == u } }
            let name = dev?.name ?? (uid == nil ? "Default Input" : "Missing Input")
            return ch > 0 ? "\(name) · Ch \(ch)" : name
        case .app(let id): return "App: \(AudioApps.displayName(bundleID: id))"
        }
    }
}

// MARK: the analyzer

/// Where the capture's samples go (CoreLive). write is called from audio threads.
protocol LivePipe: SongSignal {
    func write(_ samples: [Float])
    func close()
}

/// Starts the analyzer; nil = could not start. onLine / onExit may arrive on any queue (onExit:
/// the analyzer went away on its own; the core's never does, a test's fake may).
typealias LiveLauncher = (_ gap: Double, _ onLine: @escaping (String) -> Void,
                          _ onExit: @escaping (Int32) -> Void) -> LivePipe?

/// A capture that has gone quiet (system audio sends nothing while nothing plays) still has to
/// read as silence, or the analyzer would never see the gap (nor say "silence" for NO SOUND).
/// Counts the zeros to send.
struct SilenceFiller {
    let rate: Int
    let tick: TimeInterval
    private(set) var lastSamples: Date

    init(rate: Int = CoreLive.sampleRate, tick: TimeInterval = 0.5, now: Date = Date()) {
        self.rate = rate; self.tick = tick; lastSamples = now
    }

    mutating func heard(at now: Date) { lastSamples = now }

    /// Zeros to write at `now`: one tick's worth once nothing has come for longer than a tick.
    mutating func zeros(at now: Date) -> Int {
        guard now.timeIntervalSince(lastSamples) > tick else { return 0 }
        lastSamples = now
        return Int(Double(rate) * tick)
    }
}

// MARK: the controller

/// Captured audio, as 44.1 kHz mono float32 in pieces of any length.
protocol AudioCapture: AnyObject {
    /// Errors are LCD sentences ("ALLOW ..."). Either callback may arrive on any queue.
    func start(onSamples: @escaping ([Float]) -> Void, onError: @escaping (String) -> Void)
    func stop()
    /// Told when the source drops out mid-listen and the capture can't carry on (CaptureDrop).
    /// Only an input device can drop; the others keep this no-op.
    var onDrop: ((CaptureDrop) -> Void)? { get set }
}

extension AudioCapture {
    var onDrop: ((CaptureDrop) -> Void)? { get { nil } set {} }
}

/// The song Listen hears changed: started, ended, or another song began (LiveSession.song).
struct LiveSongChange: Equatable {
    /// The song that ended (nil = Listen was off) and the one heard now (nil = Listen is off).
    let from: URL?
    let to: URL?
    /// What changed it: "listen started", "new song", "gap reset", "audio boundary", a stop reason.
    let why: String
}

final class LiveController: ObservableObject {
    /// What is shown: the frozen reading while Hold is on.
    @Published private(set) var state: LiveState = .off
    /// The latest song change; per-song state follows it (FaceplateModel.follow).
    @Published private(set) var songChange = LiveSongChange(from: nil, to: nil, why: "launch")
    /// Hold is on (a button, never automatic).
    @Published private(set) var isHeld = false
    @Published private(set) var sourceName = ""
    /// What this Listen hears ("all apps except Beat Key", "input Scarlett 4i4 · Ch 3"), for the log.
    private var hearingLabel = ""
    /// A short non-error line that stands in for the lamp's caption (WAITING FOR MUSIC..., NO SOUND).
    /// nil = none.
    @Published private(set) var notice: String?
    /// The input's level while listening, 0...1 (peak, dB-scaled, falling back slowly), for the
    /// meters. 0 when Listen is off. Its own object, not a @Published here: it ticks 20 times a
    /// second, and every tick of the controller re-derived and redrew the whole face (12.6 ms of
    /// main thread per tick in the window), dropping frames from the readout's animations (0.1.50,
    /// J 2026-11-09: "very jerky clicky movements"). Only the meter segments observe it.
    let meter = LiveLevel()
    var level: Float { meter.value }
    let settings: LiveSettings
    /// New-song boundaries and one Recent Readings entry per song (SongBoundary.swift).
    let songs: SongTracker
    private var session = LiveSession()
    private let launch: LiveLauncher
    private let makeCapture: (LiveSource) -> AudioCapture?
    private let now: () -> Date
    private let devices: () -> [InputDevice]
    private let runningAppIDs: () -> Set<String>
    /// What this Listen opened (the saved source).
    private var activeSource = LiveSource.system
    private var pipe: LivePipe?
    private var capture: AudioCapture?
    private var filler: SilenceFiller?
    private var fillTimer: Timer?
    private var levelTimer: Timer?
    private var peak: Float = 0
    /// This second's input, for the log's level line (fillLock guards it).
    private var window = LevelWindow()
    private var windowSince = Date.distantPast
    private var stateLine = ChangeLine(last: LiveController.summary(.off))   // off at launch: nothing to say
    private var quitObserver: NSObjectProtocol?
    private let fillLock = NSLock()
    private var generation = 0

    init(settings: LiveSettings, launch: @escaping LiveLauncher,
         makeCapture: @escaping (LiveSource) -> AudioCapture? = LiveController.realCapture,
         now: @escaping () -> Date = Date.init, songs: SongTracker? = nil,
         devices: @escaping () -> [InputDevice] = InputDevice.all,
         runningAppIDs: @escaping () -> Set<String> = AudioApps.runningBundleIDs) {
        self.runningAppIDs = runningAppIDs
        self.settings = settings
        self.songs = songs ?? SongTracker(makeWatcher: { settings.songNames && NowPlayingWatcher.inApp ? NowPlayingWatcher() : nil }, now: now)
        self.launch = launch
        self.makeCapture = makeCapture
        self.now = now
        self.devices = devices
        // App quit: say Listen stopped because of it (the log's last word on the session).
        quitObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in
            guard let self = self, self.state.isActive else { return }
            self.stop(reason: "app quit")
            AppLog.flush()
        }
    }

    deinit { if let o = quitObserver { NotificationCenter.default.removeObserver(o) } }

    static func realCapture(_ s: LiveSource) -> AudioCapture? {
        switch s {
        case .system:
            if #available(macOS 13.0, *) { return SystemAudioCapture() }
            return nil
        case .input(let uid, let ch):
            return InputCapture(deviceUID: uid, channel: ch)
        case .app(let id):
            if #available(macOS 13.0, *) { return SystemAudioCapture(appBundleID: id) }
            return nil
        }
    }

    func toggle() { state.isActive ? stop(reason: "user stop") : start() }

    /// New Song: drop everything heard, now, and keep listening to the same source. The analyzer is
    /// told to start over (CoreLive.newSong, the channel the player's title uses); capture and analyzer
    /// keep running. The lamp goes back to LISTENING (display colour). Off = nothing to do.
    func reset() {
        guard state.isActive else { return }
        let asked = songs.newSong()
        AppLog.log("listen: new song (" + (asked ? "the analyzer starts over" : "the analyzer had heard nothing yet")
                   + "; capture keeps running)")
        session.begin(why: "new song", releasingHold: true)
        publish()
    }

    /// `why` = why a running Listen is being started over (new song, source changed); it is
    /// logged as the old session's stop reason.
    func start(why: String = "restarted") {
        let songWhy = state.isActive ? why : "listen started"
        stop(reason: why)
        generation += 1
        let gen = generation
        let devs = devices()
        let saved = settings.source
        activeSource = saved
        sourceName = LiveSettings.name(of: saved, devices: devs)
        if case .missing(let text) = LiveSourcePlan.plan(saved: saved, connectedUIDs: Set(devs.map(\.uid)),
                                                          runningAppIDs: runningAppIDs()) {
            // one line naming what is missing; then the normal error path (it logs the stop)
            switch saved {
            case .app(let id):
                AppLog.log("listen: not started: saved app \(id) is not open; no other source is used; saved choice kept")
            case .input(let uid, let ch):
                AppLog.log("listen: not started: saved input (uid \(uid ?? "default"), ch \(ch)) is not connected (connected: "
                           + (devs.isEmpty ? "none" : devs.map { "\($0.name) [\($0.uid)]" }.joined(separator: ", "))
                           + "); no other source is used; saved choice kept")
            case .system:
                break   // never missing (plan)
            }
            fail(text, gen: gen); return
        }
        AppLog.log("listen: start · source \(sourceName) (\(saved.stored)) · gap \(settings.gap) s")
        hearingLabel = LiveController.hearing(saved, name: sourceName)
        AppLog.log("listen: hearing \(hearingLabel)")
        guard let cap = makeCapture(saved) else {
            AppLog.log("listen: no capture for \(saved.stored)")
            fail("SYSTEM AUDIO NEEDS MACOS 13 OR NEWER", gen: gen); return
        }
        let onLine: (String) -> Void = { [weak self] line in
            DispatchQueue.main.async { self?.receive(line, gen: gen) }
        }
        let onExit: (Int32) -> Void = { [weak self] code in
            DispatchQueue.main.async {
                guard let self = self, gen == self.generation, self.state.isActive else { return }
                self.fail("THE ANALYZER STOPPED (EXIT \(code))", gen: gen)
            }
        }
        guard let p = launch(settings.gap, onLine, onExit) else {
            fail("THE ANALYZER WOULDN'T START", gen: gen); return
        }
        pipe = p
        capture = cap
        session.begin(why: songWhy)
        publish()
        songs.begin(signal: p)
        fillLock.lock(); filler = SilenceFiller(now: now())
        window = LevelWindow(); windowSince = now(); fillLock.unlock()
        run(cap, into: p, gen: gen)
        let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in self?.fillSilence() }
        RunLoop.main.add(t, forMode: .common)
        fillTimer = t
        let lt = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in self?.tickLevel() }
        RunLoop.main.add(lt, forMode: .common)
        levelTimer = lt
    }

    /// Starts `cap` feeding the analyzer.
    private func run(_ cap: AudioCapture, into p: LivePipe, gen: Int) {
        cap.onDrop = { [weak self] drop in
            DispatchQueue.main.async { self?.inputDropped(drop, gen: gen) }
        }
        cap.start(onSamples: { [weak self, weak p] samples in
            guard let self = self else { return }
            let pk = samples.reduce(Float(0)) { max($0, abs($1)) }
            self.fillLock.lock(); self.filler?.heard(at: self.now()); self.peak = max(self.peak, pk)
            self.window.add(samples, peak: pk)
            self.fillLock.unlock()
            p?.write(samples)
        }, onError: { [weak self] message in
            DispatchQueue.main.async { self?.fail(message, gen: gen) }
        })
    }

    static let waitingNotice = "WAITING FOR MUSIC..."
    /// Peak (0...1) that counts as music again after the input dropped (about -60 dBFS).
    static let musicPeak: Float = 0.001

    /// The input dropped out mid-listen (device unplugged, format changed). `.waiting`: not an error;
    /// Listening stays on with a calm notice while the capture restarts itself on the device
    /// (InputCapture). `.gone`: the source will not come back, so Listen fails with the error; it never
    /// switches to another source (LiveSourcePlan, the same rule as at the start).
    func inputDropped(_ drop: CaptureDrop, gen: Int) {
        guard gen == generation, state.isActive else { return }
        switch drop {
        case .waiting:
            AppLog.log("listen: input \(sourceName) dropped out; still listening, LCD says \"\(LiveController.waitingNotice)\"")
            notice = LiveController.waitingNotice
        case .gone(let why):
            let id: String
            switch activeSource {
            case .input(let uid, let ch): id = "uid \(uid ?? "default"), ch \(ch)"
            case .app(let bid): id = "app \(bid)"
            case .system: id = "system"
            }
            AppLog.log("listen: \(hearingLabel) is gone (\(id); \(why)); no other source is used; failing")
            fail(LiveSourcePlan.lostText(for: activeSource), gen: gen)
        }
    }

    /// The meter (20 Hz): the loudest sample since the last tick, falling back at most 20 % per
    /// tick. Once a second it also logs the level; never per tick.
    func tickLevel() {
        let t = now()
        fillLock.lock()
        let pk = peak; peak = 0
        var second: LevelSecond?
        if t.timeIntervalSince(windowSince) >= 1 { second = window.take(); windowSince = t }
        fillLock.unlock()
        let next = max(LevelMeter.scale(pk), level * 0.8)
        if abs(next - level) > 0.004 { meter.value = next < 0.01 ? 0 : next }
        // "Waiting for music" ends with the first real sound after the drop.
        if pk > LiveController.musicPeak, notice == LiveController.waitingNotice, state.isActive {
            AppLog.log("listen: sound is back after the input dropped; \"\(LiveController.waitingNotice)\" cleared")
            notice = nil
        }
        if let s = second, state.isActive { AppLog.log("listen: " + s.text) }
    }

    static let noSoundNotice = "NO SOUND · CHECK SOURCE"

    /// NO SOUND from the analyzer's own silence events, the one judge of silence: up when its
    /// rule trips (the same moment it resets the reading), cleared when it hears sound again.
    private func noSound(db: Double) {
        AppLog.log("listen: analyzer says silence (it measured \(String(format: "%.1f", db)) dB rms) from \(hearingLabel); LCD says \"\(LiveController.noSoundNotice)\"")
        notice = LiveController.noSoundNotice
    }

    private func soundBack(db: Double, after: Double) {
        AppLog.log("listen: analyzer says sound back (it measured \(String(format: "%.1f", db)) dB rms) after \(String(format: "%.1f", after)) s silent; NO SOUND cleared")
        if notice == LiveController.noSoundNotice { notice = nil }
    }

    /// What a source hears, for the log: System Audio is every app but Beat Key itself.
    static func hearing(_ source: LiveSource, name: String) -> String {
        switch source {
        case .system: return "all apps except Beat Key"
        case .input: return "input \(name)"
        case .app(let id): return "only the app \(id)"
        }
    }

    func fillSilence() {
        fillLock.lock()
        let n = filler?.zeros(at: now()) ?? 0
        fillLock.unlock()
        if n > 0 { pipe?.write([Float](repeating: 0, count: n)) }
    }

    /// `reason` lands in the log: user stop, new song, source changed, app quit, a download took
    /// the LCD... Nothing is logged when Listen was already off.
    func stop(reason: String = "user stop") {
        if state.isActive { AppLog.log("listen: stopped (\(reason))") }
        teardown()
        session.end(why: reason)
        publish()
    }

    func giveWay(to what: String) {
        stop(reason: "the LCD went to \(what)")
        if session.isHeld { AppLog.log("listen: hold released (the LCD went to \(what))"); setHold(false) }
    }

    var heldNote: String? { session.heldNote }

    /// Logs each change of what Listen shows (key, %, BPM, lamp), never a repeat.
    private func publish() {
        let d = LiveController.summary(session.state) + (session.isHeld ? " (held)" : "")
        if let line = stateLine.next(d) { AppLog.log("listen: \(line) · source \(sourceName)") }
        if session.hearing != songChange.to {
            songChange = LiveSongChange(from: songChange.to, to: session.hearing, why: session.songWhy)
        }
        state = session.state
        if isHeld != session.isHeld { isHeld = session.isHeld }
    }

    /// Hold / Release. False = nothing to hold yet.
    @discardableResult
    func setHold(_ on: Bool) -> Bool {
        let ok = session.setHold(on)
        publish()
        return ok
    }

    @discardableResult
    func toggleHold() -> Bool { setHold(!session.isHeld) }
    var canHold: Bool { session.canHold }

    private func teardown() {
        if notice != nil { notice = nil }
        songs.end()
        fillTimer?.invalidate()
        fillTimer = nil
        levelTimer?.invalidate()
        levelTimer = nil
        if level != 0 { meter.value = 0 }
        capture?.stop()
        capture = nil
        pipe?.close()
        pipe = nil
        fillLock.lock(); filler = nil; fillLock.unlock()
    }

    /// What took the LCD from Listen, for its stop reason ("download / analysis (downloading)").
    static func engineLabel(_ s: ViewState) -> String {
        switch s {
        case .idle: return "idle"
        case .working(let stage): return "a download or analysis (\(stage))"
        case .done: return "a download's result"
        case .analyzed: return "a file's result"
        case .failed: return "an error"
        case .needsLogin: return "a login prompt"
        case .doctor: return "Run Doctor"
        }
    }

    /// One log line's worth of Listen's state (the key list, not the whole Result), with the lamp.
    static func summary(_ s: LiveState) -> String {
        func keys(_ r: Result) -> String { r.keys.prefix(3).map { "\($0.0) \($0.1)%" }.joined(separator: ", ") }
        let lamp = s.lamp.map { " · lamp \($0.logName)" } ?? ""
        switch s {
        case .off: return "off"
        case .listening: return "listening" + lamp
        case .failed(let m): return "FAILED: \(m)"
        case .held(let r): return "off, holding \(keys(r)) · bpm \(r.bpm ?? "-")" + lamp
        case .reading(let r): return "reading \(keys(r)) · bpm \(r.bpm ?? "-")" + lamp
        }
    }

    private func fail(_ message: String, gen: Int) {
        guard gen == generation else { return }
        AppLog.log("listen: stopped (error: \(message))")
        teardown()
        session.fail(message)
        publish()
    }

    /// One analyzer line, on the main queue in the order it was printed: a reading is given the
    /// song heard now, so a reset / boundary line before it has already begun the next song.
    func receive(_ line: String, gen: Int? = nil) {
        guard let e = LiveEvent.parse(line: line, song: session.songFile) else { return }
        handle(e, gen: gen)
    }

    func handle(_ e: LiveEvent, gen: Int? = nil) {
        if let g = gen, g != generation { return }
        if case .error(let m) = e { fail(m, gen: generation); return }
        if state.isActive {
            if case .silence(let db) = e { noSound(db: db) }
            if case .sound(let db, let after) = e { soundBack(db: db, after: after) }
        }
        if songs.observe(e) { return }
        session.feed(e)
        publish()
    }
}
