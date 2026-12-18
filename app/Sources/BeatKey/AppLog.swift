import AppKit
import Darwin
import os

/// Beat Key's own log: ~/Library/Logs/Beat Key/beatkey.log (also in Console under subsystem
/// com.jshriver.beatkey). Every launch, quit, crash, engine and Listen state change lands here, and
/// a run that ended without a clean quit (crash, force quit, kill) is named at the next launch.
/// Rotates at 5 MB to beatkey.1.log. The analysis core's lines come here (Core.routeLog), and so does
/// a failed download with yt-dlp's stderr tail; last-run.log beside it holds the last download's calls.
///
/// House kit (logging module): this stays Beat Key's own log, not the kit's AppLog.swift, because it
/// carries what the kit's lacks (the crash catcher, the unclean-quit marker, the test
/// sink). `AppLog.shared` at the bottom gives the pasted house modules (Report, Uninstall, Quick Keys)
/// the kit's calls (`info`, `error`, `log(level,...)`, `logFiles()`), all writing into this one file.
/// `BEATKEY_LOG_DIR` (House.logDirEnv) points the log folder elsewhere.
struct AppLog {
    private init() {}

    static let dir: URL = {
        if let o = ProcessInfo.processInfo.environment[House.logDirEnv], !o.isEmpty { return URL(fileURLWithPath: o) }
        return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/\(House.logFolder)")
    }()
    static let url = dir.appendingPathComponent("beatkey.log")
    /// The last download's yt-dlp calls and their stderr (Downloader.writeLastRun).
    static let lastRunURL = dir.appendingPathComponent("last-run.log")
    private static let marker = dir.appendingPathComponent("running.marker")
    private static let queue = DispatchQueue(label: "com.jshriver.beatkey.log")
    private static let os = Logger(subsystem: "com.jshriver.beatkey", category: "app")
    /// Pre-opened for the crash handler (only async-signal-safe calls there).
    private static var crashFD: Int32 = -1

    static var version: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "dev"
    }

    private static let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return f
    }()

    /// Unit tests never write to the user's log.
    private static let testing: Bool = {
        let p = ProcessInfo.processInfo
        return NSClassFromString("XCTestCase") != nil || p.environment["XCTestConfigurationFilePath"] != nil
            || p.environment["XCTestBundlePath"] != nil || p.processName.lowercased().contains("xctest")
            || p.processName.hasSuffix("PackageTests")
    }()

    private static let sinkLock = NSLock()
    private static var _sink: ((String) -> Void)?
    /// Tests only: every line ("[Tag] text") also goes here, so a test can assert what would be
    /// logged. Unit tests still never write the user's log file.
    static var sink: ((String) -> Void)? {
        get { sinkLock.lock(); defer { sinkLock.unlock() }; return _sink }
        set { sinkLock.lock(); _sink = newValue; sinkLock.unlock() }
    }

    private static var _fileWritesOff = false
    /// After a clean Uninstall the log folder is in the Trash: from then on every line goes to the unified log
    /// only (a file write would recreate ~/Library/Logs/Beat Key). Set by HouseUninstall.perform; never cleared
    /// in a run (tests reset it).
    static var fileWritesOff: Bool {
        get { sinkLock.lock(); defer { sinkLock.unlock() }; return _fileWritesOff }
        set { sinkLock.lock(); _fileWritesOff = newValue; sinkLock.unlock() }
    }

    /// Waits until every line logged so far is on disk (before the app exits).
    static func flush() { queue.sync {} }

    static func log(_ line: String, file: String = #fileID) {
        let tag = (file as NSString).lastPathComponent.replacingOccurrences(of: ".swift", with: "")
        emit(tag: tag, line: line)
    }

    /// The one writer: the file line is "<time> [tag] text"; the unified log always, the file unless
    /// `fileWritesOff` (after a clean Uninstall).
    fileprivate static func emit(tag: String, line: String) {
        sink?("[\(tag)] \(line)")
        guard !testing else { return }
        let text = "\(stamp.string(from: Date())) [\(tag)] \(line)\n"
        os.log("\(line, privacy: .public)")
        guard !fileWritesOff else { return }
        queue.async {
            let fm = FileManager.default
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            if let a = try? fm.attributesOfItem(atPath: url.path), (a[.size] as? Int ?? 0) > 5_000_000 {
                rotate(url, to: dir.appendingPathComponent("beatkey.1.log"), crashFD: &crashFD)
            }
            if !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
            guard let h = try? FileHandle(forWritingTo: url) else { return }
            h.seekToEndOfFile()
            h.write(Data(text.utf8))
            try? h.close()
        }
    }

    /// Moves the live log to `old` (replacing it). A crash handler's descriptor (`crashFD` >= 0) is pointed at
    /// the new live file before the old descriptor closes, so a crash after a rotation lands in the live log.
    /// On the log queue (or in a test).
    static func rotate(_ live: URL, to old: URL, crashFD: inout Int32) {
        let fm = FileManager.default
        try? fm.removeItem(at: old)
        do { try fm.moveItem(at: live, to: old) } catch {
            os.log("log rotation failed: \(String(describing: error), privacy: .public)")
            return
        }
        guard crashFD >= 0 else { return }
        let fresh = open(live.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fresh >= 0 else {
            os.log("log rotation: could not reopen the crash log (errno \(errno)); crashes go to beatkey.1.log")
            return
        }
        let previous = crashFD
        crashFD = fresh
        close(previous)
    }

    /// At launch: name an unclean end of the previous run, start this one, catch crashes.
    static func launched() {
        guard !testing else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let prev = try? String(contentsOf: marker, encoding: .utf8) {
            log("PREVIOUS RUN DID NOT QUIT CLEANLY (crash, force quit or kill): \(prev)")
        }
        let info = ProcessInfo.processInfo
        let me = "version \(version), pid \(info.processIdentifier), started \(stamp.string(from: Date()))"
        try? me.write(to: marker, atomically: true, encoding: .utf8)
        log("LAUNCH \(me), macOS \(info.operatingSystemVersionString)")
        installCrashHandlers()
    }

    static func quitting(_ why: String) {
        log("QUIT (\(why))")
        queue.sync {}
        try? FileManager.default.removeItem(at: marker)
    }

    /// The signal handler's only memory, made before any signal: it never allocates (async-signal-safe).
    private static let crashFrames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 64)
    private static let crashDigits = UnsafeMutablePointer<UInt8>.allocate(capacity: 12)

    private static func installCrashHandlers() {
        _ = (crashFrames, crashDigits)   // initialise the lazy statics now, never inside the handler
        crashFD = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        NSSetUncaughtExceptionHandler { e in
            AppLog.log("CRASH uncaught exception \(e.name.rawValue): \(e.reason ?? "")\n" + e.callStackSymbols.joined(separator: "\n"))
            AppLog.queue.sync {}
        }
        for sig in [SIGSEGV, SIGBUS, SIGILL, SIGABRT, SIGFPE, SIGTRAP] {
            signal(sig) { s in
                let fd = AppLog.crashFD
                if fd >= 0 {
                    let head: StaticString = "\n!!! CRASH signal "
                    write(fd, head.utf8Start, head.utf8CodeUnitCount)
                    // the signal number, written right to left into the fixed buffer
                    let d = AppLog.crashDigits
                    var n = s, i = 12
                    repeat { i -= 1; d[i] = UInt8(48 + n % 10); n /= 10 } while n > 0 && i > 0
                    write(fd, d + i, 12 - i)
                    let tail: StaticString = " — backtrace:\n"
                    write(fd, tail.utf8Start, tail.utf8CodeUnitCount)
                    let c = backtrace(AppLog.crashFrames, 64)
                    backtrace_symbols_fd(AppLog.crashFrames, c, fd)
                }
                signal(s, SIG_DFL)
                raise(s)
            }
        }
    }
}

// MARK: - The house kit's AppLog calls (pasted modules use these; Beat Key's own code uses AppLog.log)

extension AppLog {
    static let shared = AppLog()

    enum Level: String { case debug = "DEBUG", info = "INFO", warn = "WARN", error = "ERROR" }

    func log(_ level: Level, _ category: String, _ message: String) {
        // Errors and warnings are marked in the line; info reads like every other Beat Key line.
        let line = level == .info || level == .debug ? message : "\(level.rawValue): \(message)"
        AppLog.emit(tag: category, line: line)
    }
    func debug(_ category: String, _ message: String) { log(.debug, category, message) }
    func info(_ category: String, _ message: String) { log(.info, category, message) }
    func warn(_ category: String, _ message: String) { log(.warn, category, message) }
    func error(_ category: String, _ message: String) { log(.error, category, message) }

    /// Every log file, live first: this launch's beatkey.log, the rotated beatkey.1.log, last-run.log.
    /// A Report attaches these (the live one always).
    func logFiles() -> [URL] {
        let fm = FileManager.default
        let older = AppLog.dir.appendingPathComponent("beatkey.1.log")
        return [AppLog.url, older, AppLog.lastRunURL].filter { fm.fileExists(atPath: $0.path) }
    }
}
