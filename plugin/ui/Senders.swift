import AppKit
import Foundation

// The face's two buttons (plan §S).
//   SEND AUTO-TUNE: the plug-in writes Auto-Key's hand-off itself, through the shared writer
//                   (BeatKeyShared/AutoTuneSend.swift, the app's own code). No app needed.
//   SEND BPM:       the plug-in asks the Beat Key app, the app's Send to DAW drivers set the tempo,
//                   the app answers, the face reads the session tempo back as the proof.
//                   Contract: BeatKeyShared/PluginSend.swift, docs/protocol-beatkey-broadcast.md.
// Every outcome is one log line (bkp_log_send) and one short line on the face. Never silent. A send that
// fails also writes its one beatkey.log line (PluginErrorLog: SEND BPM app-listener, SEND AUTO-TUNE
// autotune-send), as DOWNLOAD does.

/// What a send ends with, for the face: one short line, a longer detail (tooltip + log), an optional link.
struct SendResult: Equatable {
    var ok: Bool
    var line: String
    var detail: String
    var link: URL? = nil
}

enum AutoTuneButton {
    /// The reference pitch the app would send: the app's own setting (read only, from its domain),
    /// else A = 440.
    static func referencePitch(_ defaults: UserDefaults? = UserDefaults(suiteName: PluginSend.appBundleID)) -> Double {
        guard let v = defaults?.object(forKey: Tuning.defaultsKey) as? Double, v.isFinite else { return Tuning.defaultReference }
        return Tuning.clamp(v)
    }

    /// Writes the key to Auto-Tune's hand-off. `key` = the key in use (Auto-Tune's spelling).
    static func send(token: UInt64, key: String?, reference: Double = referencePitch(),
                     to url: URL = AutoTuneSend.handoffURL) -> SendResult {
        guard let key, KeyNames.parse(key) != nil else {
            let r = SendResult(ok: false, line: "No key yet.", detail: "SEND AUTO-TUNE: no key to send yet; nothing written")
            FaceLog.send(token, what: "AUTO-TUNE", value: key ?? "-", ok: false, outcome: r.detail)
            return r
        }
        let ref = Tuning.refText(reference)
        do {
            try AutoTuneSend.write(key: key, referencePitch: reference, to: url)
        } catch {
            // the writer's own reason, in both logs
            let r = SendResult(ok: false, line: "Auto-Tune hand-off failed. See log.", detail: "\(error)")
            FaceLog.send(token, what: "AUTO-TUNE", value: key, ok: false, outcome: r.detail)
            PluginErrorLog.write(.autotuneSend, "SEND AUTO-TUNE \(key) failed: \(error)")
            return r
        }
        let r = SendResult(ok: true, line: "Auto-Tune ← \(key) · A=\(ref)",
                           detail: "wrote \(url.path) (key \(key), A=\(ref))")
        FaceLog.send(token, what: "AUTO-TUNE", value: key, ok: true, outcome: r.detail)
        return r
    }
}

/// The one hand-off to the Beat Key app behind SEND BPM and DOWNLOAD (plugin F5: these were two copies).
/// It owns: the sandbox and install checks, the app's `reading` answer as the sign it is listening, ping a
/// running app (or open it without bringing it forward, then ping), "send anyway" when a running app stays
/// quiet, the press kept alive until it is done (even if the face closes), and the clean-up. The owner gives
/// the payload (`post`, called once), handles its own reply notification, arms its own timeouts through
/// `timer`, and ends the hand-off with `end()` from its finish.
final class AppHandoff {
    /// The outside world, swappable for tests (plugin/test/face_test.swift).
    struct Env {
        var appURL: () -> URL?
        var appRunning: () -> Bool
        /// Opens the app without bringing it forward; calls back with nil or the reason it failed.
        var launch: (URL, @escaping (String?) -> Void) -> Void
        var post: (Notification.Name, [String: Any]?) -> Void
        var observe: (Notification.Name, @escaping ([AnyHashable: Any]?) -> Void) -> NSObjectProtocol
        var unobserve: (NSObjectProtocol) -> Void
        var sandboxed: () -> Bool
        var host: () -> (bundleID: String, name: String, pid: Int)
        var pluginTimeout: TimeInterval = PluginSend.pluginTimeout
        var launchWait: TimeInterval = PluginSend.launchWait
        /// How long a running app gets to answer the "are you listening" ping before the send goes anyway.
        var pingWait: TimeInterval = 3
        var readBackWait: TimeInterval = 2

        static var live: Env {
            Env(appURL: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: PluginSend.appBundleID) },
                appRunning: { !NSRunningApplication.runningApplications(withBundleIdentifier: PluginSend.appBundleID).isEmpty },
                launch: { url, done in
                    let c = NSWorkspace.OpenConfiguration()
                    c.activates = false
                    c.addsToRecentItems = false
                    NSWorkspace.shared.openApplication(at: url, configuration: c) { _, error in
                        DispatchQueue.main.async { done(error.map { "\($0.localizedDescription)" }) }
                    }
                },
                post: { name, info in
                    DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: info,
                                                                                 deliverImmediately: true)
                },
                observe: { name, handler in
                    DistributedNotificationCenter.default().addObserver(forName: name, object: nil, queue: .main) { n in
                        handler(n.userInfo)
                    }
                },
                unobserve: { DistributedNotificationCenter.default().removeObserver($0) },
                sandboxed: { ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil },
                host: {
                    let b = Bundle.main
                    let name = (b.object(forInfoDictionaryKey: "CFBundleName") as? String) ?? ProcessInfo.processInfo.processName
                    return (b.bundleIdentifier ?? "", name, Int(ProcessInfo.processInfo.processIdentifier))
                })
        }
    }

    /// Why the hand-off failed before the app had the payload: the face's line, the log's detail, a link.
    struct Failure {
        var line: String
        var detail: String
        var link: URL? = nil
    }

    static let readingName = Notification.Name("com.jshriver.beatkey.reading")
    static let requestName = Notification.Name("com.jshriver.beatkey.request")

    /// Presses in flight, kept alive (with their owner) until `end()`.
    private static var running: [ObjectIdentifier: AppHandoff] = [:]

    let token: UInt64
    let env: Env
    /// The log's prefix ("send BPM 120.00", "download").
    let what: String
    private(set) var finished = false
    private var posted = false
    private var owner: AnyObject?
    private var observers: [NSObjectProtocol] = []
    private var timers: [Timer] = []
    private var post: () -> Void = {}
    private var fail: (Failure) -> Void = { _ in }

    init(token: UInt64, what: String, env: Env) {
        self.token = token
        self.what = what
        self.env = env
    }

    /// Main thread. `feature` names the button for the sandbox line ("SEND BPM"), `payload` what the
    /// notification would carry ("the BPM"); `notInstalled` is the owner's line when the app is missing.
    func start(owner: AnyObject, feature: String, payload: String, notInstalled: Failure, replyName: Notification.Name,
               progress: @escaping (String) -> Void, onReply: @escaping ([AnyHashable: Any]?) -> Void,
               post: @escaping () -> Void, fail: @escaping (Failure) -> Void) {
        self.owner = owner
        self.post = post
        self.fail = fail
        AppHandoff.running[ObjectIdentifier(self)] = self
        if env.sandboxed() {
            fail(Failure(line: "Sandboxed host: \(feature) can't reach the Beat Key app.",
                         detail: "the host is sandboxed (APP_SANDBOX_CONTAINER_ID set): a distributed notification cannot carry \(payload) to the Beat Key app"))
            return
        }
        guard let app = env.appURL() else { fail(notInstalled); return }
        // the app answers `request` with a `reading`: that is how we know it is listening
        observers.append(env.observe(AppHandoff.readingName) { [weak self] _ in self?.send() })
        observers.append(env.observe(replyName) { [weak self] info in
            guard let self, !self.finished else { return }
            onReply(info)
        })
        if env.appRunning() {
            ping(for: env.pingWait, launched: false)
        } else {
            progress("Opening Beat Key…")
            FaceLog.line(token, "\(what): the Beat Key app is not running; opening \(app.path)")
            env.launch(app) { [weak self] err in
                guard let self, !self.finished else { return }
                if let err { self.fail(Failure(line: "Couldn't open Beat Key.", detail: "opening \(app.path) failed: \(err)")) }
                else { self.ping(for: self.env.launchWait, launched: true) }
            }
        }
    }

    /// Posts `request` every half second until the app answers or `wait` passes.
    private func ping(for wait: TimeInterval, launched: Bool) {
        let started = Date()
        env.post(AppHandoff.requestName, nil)
        timer(0.5, repeats: true) { [weak self] t in
            guard let self, !self.finished, !self.posted else { t.invalidate(); return }
            if Date().timeIntervalSince(started) >= wait {
                t.invalidate()
                if launched {
                    self.fail(Failure(line: "Beat Key didn't start listening.", detail: "the app was opened but did not answer within \(Int(wait)) s"))
                } else {
                    // a running app that does not answer `request` may still take the payload; the owner's timeout judges
                    FaceLog.line(self.token, "\(self.what): the app did not answer the ping in \(Int(wait)) s; sending anyway")
                    self.send()
                }
                return
            }
            self.env.post(AppHandoff.requestName, nil)
        }
    }

    /// The payload goes out once.
    private func send() {
        guard !finished, !posted else { return }
        posted = true
        post()
    }

    /// A timer the hand-off owns: invalidated by `end()`.
    @discardableResult
    func timer(_ seconds: TimeInterval, repeats: Bool, _ block: @escaping (Timer) -> Void) -> Timer {
        let t = Timer(timeInterval: seconds, repeats: repeats, block: block)
        RunLoop.main.add(t, forMode: .common)
        timers.append(t)
        return t
    }

    /// Done: timers stopped, observers removed, the press let go. Called once, from the owner's finish.
    func end() {
        guard !finished else { return }
        finished = true
        timers.forEach { $0.invalidate() }
        timers = []
        observers.forEach(env.unobserve)
        observers = []
        owner = nil
        AppHandoff.running[ObjectIdentifier(self)] = nil
    }
}

/// One SEND BPM press, from the press to the read-back, through AppHandoff.
final class BPMSend {
    let token: UInt64
    let bpm: Double
    let requestID = UUID().uuidString
    private let handoff: AppHandoff
    private let readHostTempo: () -> Double?
    private let hostTempoBefore: Double?
    private let progress: (String) -> Void
    private let done: (SendResult) -> Void

    init(token: UInt64, bpm: Double, hostTempo: @escaping () -> Double?, env: AppHandoff.Env = .live,
         progress: @escaping (String) -> Void, done: @escaping (SendResult) -> Void) {
        self.token = token
        self.bpm = bpm
        self.handoff = AppHandoff(token: token, what: "send BPM \(PluginSend.bpmText(bpm))", env: env)
        self.readHostTempo = hostTempo
        self.hostTempoBefore = hostTempo()
        self.progress = progress
        self.done = done
    }

    var bpmText: String { PluginSend.bpmText(bpm) }
    private var env: AppHandoff.Env { handoff.env }

    /// Main thread.
    func start() {
        FaceLog.line(token, "send BPM \(bpmText): pressed (request \(requestID.prefix(8)))")
        handoff.start(owner: self, feature: "SEND BPM", payload: "the BPM",
                      notInstalled: .init(line: "SEND BPM needs the Beat Key app.",
                                          detail: "the Beat Key app (\(PluginSend.appBundleID)) is not installed; SEND AUTO-TUNE and the reading work without it",
                                          link: PluginSend.downloadURL),
                      replyName: PluginSend.sentName, progress: progress,
                      onReply: { [weak self] info in self?.reply(info) },
                      post: { [weak self] in self?.post() },
                      fail: { [weak self] f in self?.finish(SendResult(ok: false, line: f.line, detail: f.detail, link: f.link)) })
    }

    private func post() {
        let h = env.host()
        let req = PluginSend.Request(requestID: requestID, bpm: bpm, hostBundleID: h.bundleID, hostName: h.name, hostPid: h.pid)
        progress("Sending \(bpmText)…")
        FaceLog.line(token, "send BPM \(bpmText): posted to the app (host \(h.bundleID.isEmpty ? h.name : h.bundleID), pid \(h.pid))")
        env.post(PluginSend.sendName, req.userInfo)
        handoff.timer(env.pluginTimeout, repeats: false) { [weak self] _ in
            guard let self, !self.handoff.finished else { return }
            self.finish(SendResult(ok: false, line: "Beat Key app didn't answer. Update it?",
                                   detail: "no answer from the Beat Key app in \(Int(self.env.pluginTimeout)) s (an app older than the plug-in does not know SEND BPM)"))
        }
    }

    private func reply(_ info: [AnyHashable: Any]?) {
        guard let r = PluginSend.Reply.decode(info), r.requestID == requestID else { return }
        guard r.ok else {
            finish(SendResult(ok: false, line: r.message.isEmpty ? "The DAW didn't take it." : r.message,
                              detail: "the app answered: \(r.message)"))
            return
        }
        readBack(appMessage: r.message, started: Date())
    }

    /// The proof: the session tempo, read from the host, moves to the BPM sent.
    private func readBack(appMessage: String, started: Date) {
        handoff.timer(0.1, repeats: true) { [weak self] t in
            guard let self, !self.handoff.finished else { t.invalidate(); return }
            let now = self.readHostTempo()
            if let now, abs(now - self.bpm) < 0.005 {
                t.invalidate()
                self.finish(SendResult(ok: true, line: "Session tempo \(PluginSend.bpmText(now))",
                                       detail: "the app: \(appMessage); the host now reports \(PluginSend.bpmText(now))"))
            } else if Date().timeIntervalSince(started) >= self.env.readBackWait {
                t.invalidate()
                if let now {
                    self.finish(SendResult(ok: false, line: "Session still \(PluginSend.bpmText(now))",
                                           detail: "the app said: \(appMessage); but the host still reports \(PluginSend.bpmText(now)) after \(self.env.readBackWait) s"))
                } else {
                    self.finish(SendResult(ok: true, line: "Sent \(self.bpmText). Host won't say its tempo.",
                                           detail: "the app: \(appMessage); this host does not report its tempo to plug-ins, so it cannot be read back"))
                }
            }
        }
    }

    private func finish(_ r: SendResult) {
        guard !handoff.finished else { return }
        handoff.end()
        let before = hostTempoBefore.map { " (session was \(PluginSend.bpmText($0)))" } ?? ""
        FaceLog.send(token, what: "BPM", value: bpmText, ok: r.ok, outcome: r.detail + before)
        if !r.ok {   // a failed hand-off to the app: its one beatkey.log line, what the app's REPORT sends
            PluginErrorLog.write(.appListener, "SEND BPM \(bpmText) failed: \(r.detail)\(before)", host: env.host().name)
        }
        done(r)
    }
}

final class DownloadSend {
    let token: UInt64
    let kind: PluginDownload.Kind
    let url: String
    let path: String
    let placement: DownloadPlacement?
    let requestID = UUID().uuidString
    private let handoff: AppHandoff
    private let quiet: TimeInterval
    private let progress: (String) -> Void
    private let done: (PluginDownload.Reply) -> Void
    private var quietTimer: Timer?

    init(token: UInt64, kind: PluginDownload.Kind = .download, url: String = "", placement: DownloadPlacement? = nil, path: String = "", env: AppHandoff.Env = .live,
         quiet: TimeInterval = PluginDownload.quietTimeout,
         progress: @escaping (String) -> Void, done: @escaping (PluginDownload.Reply) -> Void) {
        self.token = token
        self.kind = kind
        self.url = url
        self.path = path
        self.placement = placement
        self.handoff = AppHandoff(token: token, what: kind.word, env: env)
        self.quiet = quiet
        self.progress = progress
        self.done = done
    }

    private var env: AppHandoff.Env { handoff.env }
    private var where_: String { kind == .download ? "\(placement?.label ?? "Save only"), " : "" }

    func start() {
        FaceLog.line(token, "\(kind.word): pressed (\(where_)request \(requestID.prefix(8)))")
        handoff.start(owner: self, feature: kind.button, payload: kind == .download ? "the link" : "the request",
                      notInstalled: .init(line: "\(kind.button) needs the Beat Key app.",
                                          detail: "the Beat Key app (\(PluginSend.appBundleID)) is not installed"),
                      replyName: PluginDownload.replyName, progress: progress,
                      onReply: { [weak self] info in self?.reply(info) },
                      post: { [weak self] in self?.post() },
                      fail: { [weak self] f in self?.fail(f.line, f.detail) })
    }

    private func post() {
        let h = env.host()
        let req = PluginDownload.Request(requestID: requestID, kind: kind, url: url, placement: placement, path: path, hostBundleID: h.bundleID,
                                         hostName: h.name, hostPid: h.pid)
        progress(kind == .download ? "Downloading…" : "Reading…")
        FaceLog.line(token, "\(kind.word): posted to the app (\(where_)host \(h.bundleID.isEmpty ? h.name : h.bundleID))")
        env.post(PluginDownload.requestName, req.userInfo)
        armQuiet()
    }

    private func armQuiet() {
        quietTimer?.invalidate()
        quietTimer = handoff.timer(quiet, repeats: false) { [weak self] _ in
            guard let self, !self.handoff.finished else { return }
            self.fail("Beat Key app didn't answer. Update it?",
                      "no word from the Beat Key app in \(Int(self.quiet)) s (an app older than the plug-in does not know \(kind.button))")
        }
    }

    private func reply(_ info: [AnyHashable: Any]?) {
        guard let r = PluginDownload.Reply.decode(info), r.requestID == requestID else { return }
        guard r.final else {
            progress(r.message)
            armQuiet()
            return
        }
        finish(r)
    }

    private func fail(_ line: String, _ detail: String) {
        guard !handoff.finished else { return }
        PluginErrorLog.write(.appListener, "\(kind.word) hand-off failed: \(detail)", host: env.host().name)
        finish(PluginDownload.Reply(requestID: requestID, final: true, ok: false, message: line))
    }

    private func finish(_ r: PluginDownload.Reply) {
        guard !handoff.finished else { return }
        handoff.end()
        FaceLog.line(token, "\(kind.word): \(r.ok ? "ok" : "FAILED"): \(r.message)" + (r.path.isEmpty ? "" : " (\(r.path))"))
        done(r)
    }
}
