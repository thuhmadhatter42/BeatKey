import Foundation

struct Doctor {
    static let stages = DoctorReport.stages
    static let permissionHint = DoctorReport.permissionHint
    static let notInstalledNote = "YT-DLP NOT INSTALLED"
    static let ytdlpProblem = "YT-DLP WON'T RUN · TRY AGAIN ONLINE"
    static let jsProblem = "JS RUNTIME WON'T RUN · TRY AGAIN ONLINE"

    let runtime: Runtime
    var runner: CommandRunner = RealRunner()
    var refetch: (DownloadTool) throws -> Void
    var installed: (DownloadTool) -> Bool
    var downloadsWritable: () -> Bool
    var coreCheck: () -> String?

    init(runtime: Runtime, runner: CommandRunner = RealRunner(),
         refetch: ((DownloadTool) throws -> Void)? = nil, installed: ((DownloadTool) -> Bool)? = nil,
         downloadsWritable: (() -> Bool)? = nil,
         downloads: URL = Doctor.downloadsFolder(), coreCheck: @escaping () -> String? = { Core.load() }) {
        self.coreCheck = coreCheck
        self.runtime = runtime
        self.runner = runner
        self.refetch = refetch ?? { try runtime.refetch($0) }
        self.installed = installed ?? { runtime.isInstalled($0) }
        self.downloadsWritable = downloadsWritable ?? { Doctor.probeWritable(downloads) }
    }

    static func downloadsFolder(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let d = env["BEATKEY_DOWNLOADS"], !d.isEmpty { return URL(fileURLWithPath: d) }
        return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Downloads")
    }

    static func probeWritable(_ dir: URL) -> Bool {
        let probe = dir.appendingPathComponent(".beatkey-doctor-\(getpid())")
        guard FileManager.default.createFile(atPath: probe.path, contents: Data()) else { return false }
        try? FileManager.default.removeItem(at: probe)
        return true
    }

    static func logFailure(_ call: String, _ r: (status: Int32, output: String)) {
        let tail = r.output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300)
        AppLog.log("doctor: \(call) exited \(r.status): \(tail.isEmpty ? "no output" : String(tail))")
    }

    func run(progress: (String) -> Void) -> DoctorReport {
        var fixed: [String] = []
        var problem: String?
        var note: String?

        progress(Doctor.stages[0])
        if !installed(.ytdlp) {
            note = Doctor.notInstalledNote
        } else {
            do {
                let r = try runtime.repairYtDlp(runner: runner, refetch: { try self.refetch(.ytdlp) })
                if r.restored { fixed.append("RESTORED YT-DLP") }
                if let b = r.before, b != r.after { note = "YT-DLP UPDATED TO \(r.after)" } else { note = "YT-DLP \(r.after)" }
            } catch {
                problem = Doctor.ytdlpProblem
            }
        }

        progress(Doctor.stages[1])
        for tool in ["ffmpeg", "ffprobe"] {
            let r = runner.run(runtime.binDir.appendingPathComponent(tool), ["-version"], environment: nil, timeout: 60)
            if r.status != 0 {
                Doctor.logFailure("\(tool) -version", r)
                if problem == nil { problem = "\(tool.uppercased()) WON'T RUN · REINSTALL \(Brand.wordmark)" }
            }
        }

        progress(Doctor.stages[2])
        if runtime.hasJSRuntime, installed(.deno) {
            switch checkJSRuntime() {
            case .ok: break
            case .restored: fixed.append("RESTORED DENO")
            case .broken: if problem == nil { problem = Doctor.jsProblem }
            }
        }

        progress(Doctor.stages[3])
        if let why = coreCheck() {
            AppLog.log("doctor: the analysis core is not ready: \(why)")
            if problem == nil { problem = "ANALYZER IS INCOMPLETE · REINSTALL \(Brand.wordmark)" }
        }

        progress(Doctor.stages[4])
        if !downloadsWritable() {
            AppLog.log("doctor: the downloads folder is not writable (\(Doctor.permissionHint))")
            if problem == nil { problem = Doctor.permissionHint.uppercased() }
        }

        if let p = problem { return DoctorReport(outcome: .failed, title: "DOCTOR FOUND A PROBLEM", line: p) }
        if !fixed.isEmpty {
            let v = note.map { " · \($0)" } ?? ""
            return DoctorReport(outcome: .fixed, title: "DOCTOR FIXED IT", line: fixed.joined(separator: " · ") + v)
        }
        return DoctorReport(outcome: .ok, title: "DOCTOR OK", line: (note ?? "YT-DLP OK") + " · ALL CHECKS PASSED")
    }

    private enum JSCheck { case ok, restored, broken }

    private func checkJSRuntime() -> JSCheck {
        let js = runner.run(runtime.deno, ["--version"], environment: nil, timeout: Runtime.versionTimeout)
        if js.status == 0 { return .ok }
        Doctor.logFailure("deno --version", js)
        do { try refetch(.deno) } catch {
            AppLog.log("doctor: getting a fresh Deno failed: \(error)")
            return .broken
        }
        let again = runner.run(runtime.deno, ["--version"], environment: nil, timeout: Runtime.versionTimeout)
        if again.status == 0 { return .restored }
        Doctor.logFailure("deno --version (fresh copy)", again)
        return .broken
    }
}
