import AppKit
import Foundation

final class PluginDownloadListener {
    static let shared = PluginDownloadListener()
    var recents: RecentStore?

    typealias Transport = PluginSendListener.Transport

    static let busyLine = "Beat Key is already downloading. Try again when it's done."
    static let readingLine = "Beat Key is already reading a file. Try again when it's done."
    static let toolsDeclinedLine = "Downloading from links needs yt-dlp. Choose Get It when Beat Key asks."

    private let transport: Transport
    private let makeJobs: () -> FileJobs
    private var jobsInstance: FileJobs?
    private let tools: DownloadToolsGate?
    private let savedLogin: () -> URL?
    private let dropLogin: () -> Void
    private let downloadsProbe: (() -> Bool)?
    private let importer: (URL, DownloadPlacement) -> PTSLImport.Outcome
    private let reveal: (URL) -> Void
    private let selection: (DAW, @escaping (SendOutcome, [URL]) -> Void) -> Void
    private let progressEvery: TimeInterval
    private var installed = false
    private var running: Run?

    init(transport: Transport = .distributed,
         jobs: (() -> FileJobs)? = nil,
         tools: DownloadToolsGate? = .shared,
         savedLogin: @escaping () -> URL? = {
             let f = CookieFile.appDefault()
             return YouTubeLogin.inApp && f.exists ? f.url : nil
         },
         dropLogin: @escaping () -> Void = { CookieFile.appDefault().delete() },
         downloadsProbe: (() -> Bool)? = Engine.defaultProbe(),
         importer: @escaping (URL, DownloadPlacement) -> PTSLImport.Outcome = { PTSLImport.run(file: $0, placement: $1) },
         reveal: @escaping (URL) -> Void = { NSWorkspace.shared.activateFileViewerSelecting([$0]) },
         selection: @escaping (DAW, @escaping (SendOutcome, [URL]) -> Void) -> Void = { DAWSendController.selection(in: $0, $1) },
         progressEvery: TimeInterval = 20) {
        self.transport = transport
        self.makeJobs = jobs ?? { CoreFileJobs(runtime: .appDefault()) }
        self.tools = tools
        self.savedLogin = savedLogin
        self.dropLogin = dropLogin
        self.downloadsProbe = downloadsProbe
        self.importer = importer
        self.reveal = reveal
        self.selection = selection
        self.progressEvery = progressEvery
    }

    func install() {
        guard !installed else { return }
        installed = true
        transport.observe(PluginDownload.requestName) { [weak self] info in self?.handle(info) }
        AppLog.log("plug-in download on: listening for \(PluginDownload.requestName.rawValue), answering \(PluginDownload.replyName.rawValue)")
    }

    // MARK: one request

    private final class Run {
        let req: PluginDownload.Request
        let host: String
        var attempt = 0
        var stage = "starting"
        var usedLogin = false
        var progressText = ""
        var clips = 1
        var timer: Timer?
        var finished = false
        init(_ req: PluginDownload.Request) {
            self.req = req
            host = req.hostName.isEmpty ? (req.hostBundleID.isEmpty ? "unknown host" : req.hostBundleID) : req.hostName
        }
    }

    func handle(_ info: [AnyHashable: Any]?) {
        let d = PluginDownload.Request.decode(info)
        guard let req = d.request else {
            let reason = d.refusal ?? "unreadable"
            let host = (info?["hostName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "unknown host"
            AppLog.log("ERROR plug-in download refused: \(reason)")
            PluginErrorLog.write(.appListener, "download request refused: \(reason)", host: host)
            if let rid = d.requestID { reply(.init(requestID: rid, final: true, ok: false, message: "Beat Key app refused it: \(reason).")) }
            return
        }
        let run = Run(req)
        AppLog.log("plug-in \(req.kind.word): from \(run.host) (pid \(req.hostPid), request \(req.requestID.prefix(8))), placement \(req.placement?.wire ?? "none")")
        if let now = running {
            let why = now.req.kind == .download ? "already downloading" : "already reading a file"
            AppLog.log("ERROR plug-in \(req.kind.word) refused: \(why)")
            PluginErrorLog.write(.appListener, "\(req.kind.word) request refused: \(why)", host: run.host)
            reply(.init(requestID: req.requestID, final: true, ok: false,
                        message: now.req.kind == .download ? PluginDownloadListener.busyLine : PluginDownloadListener.readingLine))
            return
        }
        running = run
        progress(run, req.kind == .download ? "Starting the download." : PluginDownloadListener.stageText("analyzing"))
        let timer = Timer(timeInterval: progressEvery, repeats: true) { [weak self, weak run] _ in
            guard let self, let run, !run.finished else { return }
            self.reply(.progress(run.req.requestID, run.progressText))
        }
        RunLoop.main.add(timer, forMode: .common)
        run.timer = timer

        switch req.kind {
        case .download: prepareDownload(run)
        case .importAudio: analyze([URL(fileURLWithPath: req.path)], run)
        case .analyzeSelection: analyzeSelection(run)
        }
    }

    private func prepareDownload(_ run: Run) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            if let probe = self.downloadsProbe, !probe() {
                DispatchQueue.main.async {
                    self.fail(run, .download, log: "download: Downloads folder not writable",
                              tell: "Beat Key can't write to your Downloads folder. Allow it in System Settings, Privacy & Security, Files and Folders, then press DOWNLOAD again.")
                }
                return
            }
            Runtime.maintenanceQueue.sync {}
            DispatchQueue.main.async { self.ensureTools(run) }
        }
    }

    private func ensureTools(_ run: Run) {
        guard let tools else { download(run, useLogin: false); return }
        tools.ensure(progress: { [weak self] s in
            self?.progress(run, PluginDownloadListener.stageText(s))
        }, done: { [weak self] outcome in
            guard let self else { return }
            switch outcome {
            case .ready:
                self.download(run, useLogin: false)
            case .notNow:
                self.fail(run, .download, log: "download: the download tools were declined (Not Now)",
                          tell: PluginDownloadListener.toolsDeclinedLine)
            case .failed(let m):
                self.fail(run, .download, log: "download: getting the download tools failed: \(m)", tell: m)
            }
        })
    }

    private func analyzeSelection(_ run: Run) {
        guard let daw = DAW.from(bundleID: run.req.hostBundleID, name: run.req.hostName), daw.canAnalyzeSelection else {
            let why = SelectionHost.refusal(run.req.hostName)
            fail(run, .analyzeSelection, log: why, tell: why)
            return
        }
        progress(run, "Getting the selection.")
        selection(daw) { [weak self] o, files in
            guard o.ok, !files.isEmpty else {
                let why = o.ok ? "Nothing came back from \(daw.name)." : o.message
                self?.fail(run, .analyzeSelection, log: why, tell: why)
                return
            }
            run.clips = files.count
            self?.analyze(files, run)
        }
    }

    private func analyze(_ files: [URL], _ run: Run) {
        let file = files[0], source = run.req.kind.source
        let there = FileManager.default.fileExists(atPath: file.path)
        guard there, !Faceplate.audioFiles([file]).isEmpty else {
            fail(run, source, log: there ? "not audio (.\(file.pathExtension))" : "no file at \(file.path)",
                 tell: there ? "Beat Key can't read that kind of file." : "That file is gone.")
            ProToolsDriver.discard(files)
            return
        }
        progress(run, PluginDownloadListener.stageText("analyzing"))
        jobs.analyze([file], onEvent: { [weak self] e in
            DispatchQueue.main.async {
                switch e {
                case .analyzed(let r): self?.analyzed(r, run)
                case .error(let why): self?.fail(run, source, log: why, tell: why)
                default: break
                }
            }
        }, onExit: { [weak self] code in
            DispatchQueue.main.async {
                self?.fail(run, source, log: "the reader stopped with no answer (exit \(code))", tell: "Beat Key stopped before it read the file.")
                ProToolsDriver.discard(files)
            }
        })
    }

    private func analyzed(_ r: Result, _ run: Run) {
        guard let bpm = r.bpm.flatMap(Double.init) else {
            let denied = r.readError == "permission"
            fail(run, run.req.kind.source, log: denied ? "macOS refused to let Beat Key read the file" : "no BPM or key in \(r.name)",
                 tell: denied ? "macOS won't let Beat Key read \(r.name). Allow it in System Settings, Privacy & Security, Files and Folders."
                              : "No BPM or key found in \(r.name). It may be too short.")
            return
        }
        let reading = PluginReading(name: r.name, keys: r.keys.map { $0.0 }, percents: r.keys.map { Double($0.1) }, bpm: bpm,
                                    bpmExact: r.bpmExact, tuningCents: r.tuningCents, chroma: r.chroma)
        finish(run, .init(requestID: run.req.requestID, final: true, ok: true,
                          message: run.clips > 1 ? "Read \(r.name), the first of \(run.clips) clips." : "Read \(r.name).",
                          path: r.file.path, bpm: String(format: "%.2f", r.bpmExact ?? bpm), key: r.keys.first?.0 ?? "", reading: reading))
    }

    private var jobs: FileJobs {
        if let j = jobsInstance { return j }
        let j = makeJobs()
        jobsInstance = j
        return j
    }

    private func download(_ run: Run, useLogin: Bool) {
        let cookies = useLogin ? savedLogin() : nil
        run.usedLogin = cookies != nil
        run.attempt += 1
        run.stage = "downloading"
        let attempt = run.attempt
        jobs.download(run.req.url, cookiesFile: cookies, onEvent: { [weak self] e in
            DispatchQueue.main.async { if run.attempt == attempt { self?.event(e, run) } }
        }, onExit: { [weak self] code in
            DispatchQueue.main.async { if run.attempt == attempt { self?.exited(code, run) } }
        })
    }

    private func event(_ e: Event, _ run: Run) {
        guard !run.finished else { return }
        switch e {
        case .stage(let s):
            run.stage = s
            progress(run, PluginDownloadListener.stageText(s))
        case .done(let r):
            run.attempt += 1
            downloaded(r, run)
        case .error(let message):
            run.attempt += 1
            if run.stage == "downloading" {
                fail(run, .download, log: "download failed: \(message)", tell: message)
            } else {
                fail(run, .download, log: "analyze failed after the download (stage \(run.stage)): \(message)", tell: message)
            }
        case .needsLogin(let reason, let message, let stale):
            run.attempt += 1
            if stale { dropLogin() }
            if !stale, !run.usedLogin, savedLogin() != nil {
                AppLog.log("plug-in download: \(reason) needs a login; retrying with the saved one")
                progress(run, "Retrying with your login.")
                download(run, useLogin: true)
                return
            }
            let tell = "Beat Key can't download that video."
            fail(run, .download, log: "download needs a YouTube login (\(reason)\(stale ? ", the saved login is stale" : ""))", tell: tell)
        case .analyzed, .renamed, .renameSkipped, .renameFailed:
            break
        }
    }

    private func exited(_ code: Int32, _ run: Run) {
        guard !run.finished else { return }
        fail(run, .download, log: "download helper stopped with no answer (exit \(code))",
             tell: "The downloader stopped unexpectedly (exit \(code)).")
    }

    private func downloaded(_ r: Result, _ run: Run) {
        recents?.record(r)
        let file = r.file
        let bpm = r.bpmExact.map { String(format: "%.2f", $0) } ?? r.bpm ?? ""
        let key = r.keys.first?.0 ?? ""
        let req = run.req
        guard let placement = req.placement, PluginDownload.isProTools(bundleID: req.hostBundleID, name: req.hostName) else {
            reveal(file)
            finish(run, .init(requestID: req.requestID, final: true, ok: true, message: "Saved \(file.lastPathComponent).",
                              path: file.path, imported: false, bpm: bpm, key: key))
            return
        }
        run.stage = "importing"
        progress(run, "Importing into Pro Tools.")
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self else { return }
            let outcome = self.importer(file, placement)
            DispatchQueue.main.async {
                switch outcome {
                case .imported:
                    self.finish(run, .init(requestID: req.requestID, final: true, ok: true,
                                           message: "Imported \(file.lastPathComponent) into Pro Tools (\(placement.label)).",
                                           path: file.path, imported: true, bpm: bpm, key: key))
                case .failed(let stage, let message):
                    self.fail(run, stage == "ptsl-connect" ? .ptslConnect : .ptslImport, log: "\(stage): \(message)", tell: message,
                              path: file.path, bpm: bpm, key: key)
                }
            }
        }
    }

    // MARK: answering

    private func progress(_ run: Run, _ text: String) {
        run.progressText = text
        reply(.progress(run.req.requestID, text))
    }

    private func fail(_ run: Run, _ source: PluginErrorLog.Source, log: String, tell: String,
                      path: String = "", bpm: String = "", key: String = "") {
        guard !run.finished else { return }
        PluginErrorLog.write(source, log, host: run.host)
        finish(run, .init(requestID: run.req.requestID, final: true, ok: false, message: tell, path: path, imported: false, bpm: bpm, key: key))
    }

    private func finish(_ run: Run, _ r: PluginDownload.Reply) {
        guard !run.finished else { return }
        run.finished = true
        run.timer?.invalidate()
        reply(r)
        running = nil
    }

    private func reply(_ r: PluginDownload.Reply) {
        if r.final {
            AppLog.log("plug-in \(running?.req.kind.word ?? "download") answered (request \(r.requestID.prefix(8))): \(r.ok ? "ok" : "FAILED"): \(r.message)")
        }
        transport.post(PluginDownload.replyName, r.userInfo)
    }

    static func stageText(_ stage: String) -> String {
        switch stage {
        case "downloading": return "Downloading."
        case "analyzing": return "Reading the key and tempo."
        case "renaming": return "Naming the file."
        case "updating": return "Updating the downloader."
        default: return stage.prefix(1).uppercased() + stage.dropFirst() + "."
        }
    }
}
