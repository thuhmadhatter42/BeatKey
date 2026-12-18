import Foundation

struct Runtime {
    let root: URL
    let arch: String
    let support: URL
    var osMajor: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion

    static func detectArch() -> String {
        var v: Int32 = 0
        var size = MemoryLayout<Int32>.size
        if sysctlbyname("hw.optional.arm64", &v, &size, nil, 0) == 0, v == 1 { return "arm64" }
        return "x86_64"
    }

    static func appDefault(env: [String: String] = ProcessInfo.processInfo.environment) -> Runtime {
        let res = Bundle.main.resourceURL ?? URL(fileURLWithPath: "/")
        let sup = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Beat Key")
        let override = env["BEATKEY_RUNTIME_ROOT"].flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0) }
        return Runtime(root: override ?? res.appendingPathComponent("runtime"), arch: detectArch(), support: sup)
    }

    var binDir: URL {
        let legacy = arch == "arm64" && osMajor == 11
        return root.appendingPathComponent(arch).appendingPathComponent(legacy ? "bin-legacy" : "bin")
    }
    var supportBin: URL { support.appendingPathComponent("bin") }
    var ytdlp: URL { path(.ytdlp) }
    var deno: URL { path(.deno) }
    var hasJSRuntime: Bool { osMajor >= 12 }
    var stamp: URL { support.appendingPathComponent(".last-ytdlp-upgrade") }

    func path(_ tool: DownloadTool) -> URL { supportBin.appendingPathComponent(tool.fileName) }
    func isInstalled(_ tool: DownloadTool) -> Bool { FileManager.default.isExecutableFile(atPath: path(tool).path) }
    var neededTools: [DownloadTool] { hasJSRuntime ? [.ytdlp, .deno] : [.ytdlp] }
    var missingTools: [DownloadTool] { neededTools.filter { !isInstalled($0) } }
    var jsRuntime: URL? { hasJSRuntime && isInstalled(.deno) ? deno : nil }

    var environment: [String: String] {
        ["PATH": "\(supportBin.path):\(binDir.path):/usr/bin:/bin", "HOME": NSHomeDirectory()]
    }

    static let versionTimeout: TimeInterval = 120
    static let upgradeTimeout: TimeInterval = 300

    static func run(_ exe: URL, _ args: [String], environment: [String: String]? = nil,
                    timeout: TimeInterval = 30) -> (status: Int32, output: String) {
        let p = Process()
        p.executableURL = exe
        p.arguments = args
        if let env = environment { p.environment = env.merging(["HOME": NSHomeDirectory()]) { a, _ in a } }
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        do { try p.run() } catch { return (-1, "\(error)") }
        var timedOut = false
        let lock = NSLock()
        let kill = DispatchWorkItem {
            lock.lock(); timedOut = true; lock.unlock()
            if p.isRunning { p.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: kill)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        kill.cancel()
        lock.lock(); let to = timedOut; lock.unlock()
        if to { return (-2, "timed out") }
        return (p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    static let maintenanceQueue = DispatchQueue(label: "com.jshriver.beatkey.maintenance")

    func launchMaintenance() {
        Runtime.maintenanceQueue.async {
            guard self.isInstalled(.ytdlp) else {
                AppLog.log("download tools: yt-dlp not installed; Beat Key asks for it on the first link")
                return
            }
            self.warmJSRuntime()
            if self.needsWeeklyUpgrade {
                do { _ = try self.repairYtDlp() } catch {}
            }
        }
    }

    func warmJSRuntime() {
        guard let js = jsRuntime else { return }
        _ = Runtime.run(js, ["--version"], timeout: Runtime.versionTimeout)
    }

    func refetch(_ tool: DownloadTool) throws {
        try ToolFetcher(runtime: self).install([tool]) { _ in }
    }

    var needsWeeklyUpgrade: Bool {
        guard let m = (try? FileManager.default.attributesOfItem(atPath: stamp.path))?[.modificationDate] as? Date
        else { return true }
        return Date().timeIntervalSince(m) > 7 * 24 * 3600
    }

    func repairYtDlp(runner: CommandRunner = RealRunner(),
                     refetch: (() throws -> Void)? = nil) throws -> YtDlpRepair {
        let restore = refetch ?? { try self.refetch(.ytdlp) }
        let (before, restoredFirst) = try restoreIfBroken(runner, restore)
        var restored = restoredFirst

        let up = runner.run(ytdlp, ["-U"], environment: nil, timeout: Runtime.upgradeTimeout)
        if up.status != 0 {
            AppLog.log("yt-dlp -U: status \(up.status): \(up.output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300))")
        }
        var after = ytdlpVersion(runner)
        if after == nil {
            AppLog.log("yt-dlp does not run after -U; ad-hoc signing it")
            let sign = runner.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["-s", "-", "-f", ytdlp.path],
                                  environment: nil, timeout: 30)
            if sign.status != 0 {
                AppLog.log("yt-dlp ad-hoc sign: status \(sign.status): \(sign.output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300))")
            }
            after = ytdlpVersion(runner)
        }
        if after == nil {
            try restoreFetched(restore)
            restored = true
            after = ytdlpVersion(runner)
        }
        guard let now = after else {
            AppLog.log("yt-dlp still does not run; downloads will fail (Run Doctor)")
            throw YtDlpRepairError.wontRun
        }
        if before != now { AppLog.log("yt-dlp is now \(now) (was \(before ?? "not running"))") }
        touchStamp()
        return YtDlpRepair(restored: restored, before: before, after: now)
    }

    func ytdlpVersion(_ runner: CommandRunner) -> String? {
        let r = runner.run(ytdlp, ["--version"], environment: nil, timeout: Runtime.versionTimeout)
        guard r.status == 0 else { return nil }
        let v = r.output.split(whereSeparator: \.isNewline).last.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        return v.isEmpty ? nil : v
    }

    private func restoreIfBroken(_ runner: CommandRunner,
                                 _ restore: () throws -> Void) throws -> (String?, Bool) {
        if let v = ytdlpVersion(runner) { return (v, false) }
        try restoreFetched(restore)
        return (nil, true)
    }

    private func restoreFetched(_ restore: () throws -> Void) throws {
        AppLog.log("yt-dlp does not run; getting a fresh copy from its GitHub release")
        do { try restore() } catch {
            AppLog.log("yt-dlp: getting a fresh copy failed: \(error)")
            throw YtDlpRepairError.refetchFailed("\(error)")
        }
    }

    func touchStamp() {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: support, withIntermediateDirectories: true)
            if !fm.fileExists(atPath: stamp.path) { fm.createFile(atPath: stamp.path, contents: Data()) }
            try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: stamp.path)
        } catch {
            AppLog.log("yt-dlp upgrade stamp \(stamp.path) not written: \(error); the next launch upgrades again")
        }
    }
}

enum DownloadTool: String, CaseIterable {
    case ytdlp
    case deno

    var fileName: String { self == .ytdlp ? "yt-dlp" : "deno" }
    var displayName: String { self == .ytdlp ? "yt-dlp" : "Deno" }
}

struct YtDlpRepair: Equatable {
    let restored: Bool
    let before: String?
    let after: String
}

enum YtDlpRepairError: Error, Equatable {
    case refetchFailed(String)
    case wontRun
}

protocol CommandRunner {
    func run(_ exe: URL, _ args: [String], environment: [String: String]?, timeout: TimeInterval) -> (status: Int32, output: String)
}

struct RealRunner: CommandRunner {
    func run(_ exe: URL, _ args: [String], environment: [String: String]?, timeout: TimeInterval) -> (status: Int32, output: String) {
        Runtime.run(exe, args, environment: environment, timeout: timeout)
    }
}
