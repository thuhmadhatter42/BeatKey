import XCTest
@testable import BeatKey

/// Answers each command by tool name + first argument, in order; records every call.
final class FakeRunner: CommandRunner {
    var answers: [String: [(Int32, String)]] = [:]
    var calls: [String] = []
    var invocations: [(exe: String, args: [String])] = []
    func run(_ exe: URL, _ args: [String], environment: [String: String]?, timeout: TimeInterval) -> (status: Int32, output: String) {
        invocations.append((exe.path, args))
        let key = "\(exe.lastPathComponent) \(args.first ?? "")"
        calls.append(key)
        guard var q = answers[key], !q.isEmpty else { return (0, "") }
        let a = q.removeFirst()
        if !q.isEmpty { answers[key] = q }   // the last answer repeats
        return a
    }
}

final class BeatKeyTests: XCTestCase {
    let rt = Runtime(root: URL(fileURLWithPath: "/R/runtime"), arch: "arm64",
                     support: URL(fileURLWithPath: "/nonexistent-beatkey-test/BeatKey"), osMajor: 14)

    // MARK: second row

    func testPickLabel() {
        XCTAssertNil(Faceplate.pickLabel([]))
        XCTAssertEqual(Faceplate.pickLabel([URL(fileURLWithPath: "/a/x.wav")]), "x.wav")
        XCTAssertEqual(Faceplate.pickLabel(["a", "b", "c"].map { URL(fileURLWithPath: "/a/\($0).mp3") }), "3 files")
    }

    func testFindCapLitRule() {
        let one = [URL(fileURLWithPath: "/a/x.wav")]
        XCTAssertFalse(Faceplate.isFindLit([], busy: false))
        XCTAssertTrue(Faceplate.isFindLit(one, busy: false))
        XCTAssertFalse(Faceplate.isFindLit(one, busy: true))
    }

    // MARK: public name

    func testPublicNameComesFromOnePlace() throws {
        XCTAssertEqual(Brand.name, "Beat Key")
        XCTAssertEqual(Brand.wordmark, "BEAT KEY")
        XCTAssertEqual(Brand.about, "About Beat Key")
        XCTAssertEqual(Brand.hide, "Hide Beat Key")
        XCTAssertEqual(Brand.quit, "Quit Beat Key")
        XCTAssertEqual(Brand.licenses, "Licenses")
        // the plist carries the same string
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()      // app/
        let plist = try XCTUnwrap(NSDictionary(contentsOf: app.appendingPathComponent("Info.plist")))
        XCTAssertEqual(plist["CFBundleName"] as? String, Brand.name)
        XCTAssertEqual(plist["CFBundleDisplayName"] as? String, Brand.name)
        XCTAssertEqual(plist["CFBundleExecutable"] as? String, "BeatKey")
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, "com.jshriver.beatkey")
    }

    // MARK: licenses

    func testLicensesFileShipsWithTheSourceOffer() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()      // app/
        let file = app.deletingLastPathComponent()
            .appendingPathComponent("THIRD-PARTY-LICENSES.md")
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertTrue(text.contains("Source for Beat Key and its modifications: https://github.com/thuhmadhatter42/BeatKey"))
        for needle in ["GNU AFFERO GENERAL PUBLIC LICENSE", "GNU GENERAL PUBLIC LICENSE", "CC BY-NC-SA 4.0",
                       "Essentia", "yt-dlp", "FFmpeg", "Deno"] {
            XCTAssertTrue(text.contains(needle), needle)
        }
    }

    // MARK: failure hints

    func testFailureHint() {
        XCTAssertEqual(Faceplate.failureHint(download: false), "TRY BEAT KEY › RUN DOCTOR")
        XCTAssertEqual(Faceplate.failureHint(download: true), "TRY BEAT KEY › RUN DOCTOR OR CHECK THE LINK")
    }

    func testPermissionRefusalSaysWhereToAllowIt() {
        let m = "Download failed: [Errno 1] Operation not permitted: '/Users/x/Downloads/a.mp3'"
        XCTAssertTrue(Faceplate.isPermissionError(m))
        XCTAssertEqual(Faceplate.errorText(m),
                       "ALLOW DOWNLOADS ACCESS IN SYSTEM SETTINGS › PRIVACY & SECURITY › FILES AND FOLDERS")
        XCTAssertFalse(Faceplate.isPermissionError("That video is private or was removed."))
        XCTAssertEqual(Faceplate.errorText("That video is private or was removed."),
                       "THAT VIDEO IS PRIVATE OR WAS REMOVED")
    }

    // MARK: doctor

    final class Counter { var n = 0 }
    func doctor(_ r: FakeRunner, refetches: Counter = Counter(), writable: Bool = true) -> Doctor {
        Doctor(runtime: rt, runner: r, refetch: { _ in refetches.n += 1 }, installed: { _ in true }, downloadsWritable: { writable }, coreCheck: { nil })
    }

    func testDoctorAllGood() {
        let r = FakeRunner()
        r.answers["yt-dlp --version"] = [(0, "2026.10.26\n")]
        var stages: [String] = []
        let rep = doctor(r).run { stages.append($0) }
        XCTAssertEqual(stages, Doctor.stages)
        XCTAssertEqual(rep, DoctorReport(outcome: .ok, title: "DOCTOR OK", line: "YT-DLP 2026.10.26 · ALL CHECKS PASSED"))
        // no Python step: the app ships none (the analyzer is the core, asked in-process)
        XCTAssertEqual(r.calls, ["yt-dlp --version", "yt-dlp -U", "yt-dlp --version",
                                 "ffmpeg -version", "ffprobe -version", "deno --version"])
    }

    func testDoctorJsRuntimeWontRun() {
        let r = FakeRunner()
        r.answers["yt-dlp --version"] = [(0, "1")]
        r.answers["deno --version"] = [(-1, "Killed: 9")]
        let rep = doctor(r).run { _ in }
        XCTAssertEqual(rep.outcome, .failed)
        XCTAssertEqual(rep.line, Doctor.jsProblem)
        XCTAssertEqual(r.calls.filter { $0 == "deno --version" }.count, 2)
    }

    func testDoctorSkipsJsOnMacos11() {
        let r = FakeRunner()
        r.answers["yt-dlp --version"] = [(0, "1")]
        r.answers["deno --version"] = [(1, "")]   // would fail: must not be asked
        let old = Runtime(root: URL(fileURLWithPath: "/R/runtime"), arch: "arm64",
                          support: URL(fileURLWithPath: "/nonexistent-beatkey-test/BeatKey"), osMajor: 11)
        var stages: [String] = []
        let rep = Doctor(runtime: old, runner: r, refetch: { _ in }, installed: { _ in true }, downloadsWritable: { true }, coreCheck: { nil }).run { stages.append($0) }
        XCTAssertEqual(stages, Doctor.stages)   // the light still steps through
        XCTAssertFalse(r.calls.contains("deno --version"))
        XCTAssertEqual(rep.outcome, .ok)
    }

    func testDoctorReportsAnUpdate() {
        let r = FakeRunner()
        r.answers["yt-dlp --version"] = [(0, "2026.10.01"), (0, "2026.10.26")]
        let rep = doctor(r).run { _ in }
        XCTAssertEqual(rep.outcome, .ok)
        XCTAssertEqual(rep.line, "YT-DLP UPDATED TO 2026.10.26 · ALL CHECKS PASSED")
    }

    func testDoctorRefetchesABrokenYtDlp() {
        let r = FakeRunner()
        r.answers["yt-dlp --version"] = [(1, ""), (1, ""), (0, "2026.08.19")]
        let n = Counter()
        let rep = doctor(r, refetches: n).run { _ in }
        XCTAssertEqual(n.n, 1)
        XCTAssertEqual(Array(r.calls.prefix(5)), ["yt-dlp --version", "yt-dlp -U", "yt-dlp --version",
                                                  "codesign -s", "yt-dlp --version"])
        XCTAssertEqual(rep, DoctorReport(outcome: .fixed, title: "DOCTOR FIXED IT", line: "RESTORED YT-DLP · YT-DLP 2026.08.19"))
    }

    func testDoctorYtDlpBeyondRepair() {
        let r = FakeRunner()
        r.answers["yt-dlp --version"] = [(-2, "timed out")]
        let rep = doctor(r).run { _ in }
        XCTAssertEqual(rep.outcome, .failed)
        XCTAssertEqual(rep.line, Doctor.ytdlpProblem)
    }

    func testDoctorFfmpegAnalyzerAndDownloadsFailures() {
        let ff = FakeRunner(); ff.answers["yt-dlp --version"] = [(0, "1")]; ff.answers["ffprobe -version"] = [(1, "")]
        XCTAssertEqual(doctor(ff).run { _ in }.line, "FFPROBE WON'T RUN · REINSTALL BEAT KEY")
        // the analyzer: the core's own rule (its weights load), asked in-process
        let inc = FakeRunner(); inc.answers["yt-dlp --version"] = [(0, "1")]
        let rep2 = Doctor(runtime: rt, runner: inc, refetch: { _ in }, installed: { _ in true }, downloadsWritable: { true },
                          coreCheck: { "The analyzer is incomplete: the tempo weights are not loaded." }).run { _ in }
        XCTAssertEqual(rep2.outcome, .failed)
        XCTAssertEqual(rep2.line, "ANALYZER IS INCOMPLETE · REINSTALL BEAT KEY")
        let dl = FakeRunner(); dl.answers["yt-dlp --version"] = [(0, "1")]
        let rep = doctor(dl, writable: false).run { _ in }
        XCTAssertEqual(rep.outcome, .failed)
        XCTAssertEqual(rep.line, Doctor.permissionHint.uppercased())
    }

    /// Every failing tool is logged with its exit status and output (only the first one reaches the LCD).
    func testDoctorLogsEveryFailingTool() {
        var lines: [String] = []
        AppLog.sink = { lines.append($0) }
        defer { AppLog.sink = nil }
        let r = FakeRunner(); r.answers["yt-dlp --version"] = [(0, "1")]
        r.answers["ffmpeg -version"] = [(134, "dyld: Library not loaded: libx")]
        r.answers["ffprobe -version"] = [(1, "Killed: 9")]
        let rep = doctor(r, writable: false).run { _ in }
        XCTAssertEqual(rep.line, "FFMPEG WON'T RUN · REINSTALL BEAT KEY")
        let log = lines.joined(separator: "\n")
        XCTAssertTrue(log.contains("doctor: ffmpeg -version exited 134") && log.contains("Library not loaded"), log)
        XCTAssertTrue(log.contains("doctor: ffprobe -version exited 1") && log.contains("Killed: 9"), log)
        XCTAssertTrue(log.contains("doctor: the downloads folder is not writable"), log)
    }

    func testDoctorStageTextAndLights() {
        XCTAssertEqual(Faceplate.stageText("doctor-ytdlp"), "DOCTOR · YT-DLP")
        XCTAssertEqual(Faceplate.stageText("doctor-ffmpeg"), "DOCTOR · FFMPEG")
        XCTAssertEqual(Faceplate.stageText("doctor-js"), "DOCTOR · JS")
        XCTAssertEqual(Faceplate.stageText("doctor-analyzer"), "DOCTOR · ANALYZER")
        XCTAssertEqual(Faceplate.doctorSteps("doctor-js").map { $0.0 }, ["YT-DLP", "FFMPEG", "JS", "ANALYZER", "DOWNLOADS"])
        XCTAssertEqual(Faceplate.doctorSteps("doctor-js").map { $0.1 }, [.done, .done, .on, .off, .off])
        XCTAssertEqual(Faceplate.doctorSteps("doctor-analyzer").map { $0.1 }, [.done, .done, .done, .on, .off])
    }

    func testEngineRunsDoctorOffMainAndIgnoresDownloads() {
        let f = FakeLauncher()
        let gate = DispatchSemaphore(value: 0)
        let r = FakeRunner(); r.answers["yt-dlp --version"] = [(0, "2026.10.26")]
        let e = Engine(runtime: rt, jobs: f, doctor: { rt in
            Doctor(runtime: rt, runner: r, refetch: { _ in }, installed: { _ in true }, downloadsWritable: { gate.wait(); return true }, coreCheck: { nil })
        })
        e.runDoctor()
        XCTAssertTrue(e.state.isBusy)
        e.download("https://a"); e.analyze([URL(fileURLWithPath: "/x.mp3")]); e.runDoctor()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(f.launches.count, 0)        // ignored while the doctor runs
        gate.signal()
        let deadline = Date().addingTimeInterval(3)
        while e.state.isBusy && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(e.state, .doctor(DoctorReport(outcome: .ok, title: "DOCTOR OK",
                                                     line: "YT-DLP 2026.10.26 · ALL CHECKS PASSED")))
        XCTAssertEqual(r.calls.filter { $0 == "yt-dlp -U" }.count, 1)   // the second runDoctor was ignored
    }

    /// Run Doctor ends by asking for a newer Beat Key: once, after the LCD shows the report.
    func testDoctorEndsWithAnUpdateCheck() {
        let r = FakeRunner(); r.answers["yt-dlp --version"] = [(0, "2026.10.26")]
        var checks = 0
        var stateAtCheck: ViewState?
        var e: Engine!
        e = Engine(runtime: rt, jobs: FakeLauncher(), doctor: { rt in
            Doctor(runtime: rt, runner: r, refetch: { _ in }, installed: { _ in true }, downloadsWritable: { true }, coreCheck: { nil })
        }, afterDoctor: { checks += 1; stateAtCheck = e.state })
        e.runDoctor()
        XCTAssertEqual(checks, 0)                  // not before the tools are checked
        let deadline = Date().addingTimeInterval(3)
        while checks == 0 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(stateAtCheck, .doctor(DoctorReport(outcome: .ok, title: "DOCTOR OK",
                                                          line: "YT-DLP 2026.10.26 · ALL CHECKS PASSED")))
    }

    // MARK: updates (Sparkle)

    func testUpdaterSettingsInInfoPlist() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()      // app/
        let plist = try XCTUnwrap(NSDictionary(contentsOf: app.appendingPathComponent("Info.plist")))
        XCTAssertEqual(plist["SUFeedURL"] as? String,
                       "https://github.com/thuhmadhatter42/BeatKey/releases/latest/download/appcast.xml")
        let key = try XCTUnwrap(plist["SUPublicEDKey"] as? String)
        XCTAssertEqual(Data(base64Encoded: key)?.count, 32)               // an ed25519 public key
        XCTAssertEqual(plist["SUEnableAutomaticChecks"] as? Bool, true)   // no "check automatically?" prompt
        XCTAssertEqual(plist["SUScheduledCheckInterval"] as? Int, 3600)
        XCTAssertNil(plist["SUEnableInstallerLauncherService"])           // not sandboxed: no XPC services
        XCTAssertEqual(Brand.checkForUpdates, "Check for Updates…")
    }

    func testUpdaterIsInertOutsideABundledApp() {
        // the test runner is no .app with a feed: no Sparkle, and a check is a no-op
        XCTAssertFalse(AppUpdater.isUpdatable(bundle: .main))
        let u = AppUpdater(bundle: .main)
        XCTAssertFalse(u.canCheck)
        u.checkForUpdates()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    /// Launch upgrade, Run Doctor and a download share one serial queue: the launch work leaves the
    /// Engine idle, and Doctor and the download wait their turn behind it.
    func testDoctorAndDownloadWaitBehindLaunchMaintenance() {
        let hold = DispatchSemaphore(value: 0)
        let started = DispatchSemaphore(value: 0)
        Runtime.maintenanceQueue.async { started.signal(); hold.wait() }   // stands in for the launch upgrade
        started.wait()
        let r = FakeRunner(); r.answers["yt-dlp --version"] = [(0, "2026.10.26")]
        let f = FakeLauncher()
        let e = Engine(runtime: rt, jobs: f, doctor: { rt in
            Doctor(runtime: rt, runner: r, refetch: { _ in }, installed: { _ in true }, downloadsWritable: { true }, coreCheck: { nil })
        })
        XCTAssertFalse(e.state.isBusy)             // the launch upgrade does not mark the Engine busy
        e.runDoctor()
        XCTAssertTrue(e.state.isBusy)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(r.calls, [])                // waiting its turn: yt-dlp untouched
        hold.signal()
        let deadline = Date().addingTimeInterval(3)
        while e.state.isBusy && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(r.calls.filter { $0 == "yt-dlp -U" }.count, 1)
        // and a download queued behind a held queue does not launch until it frees
        let hold2 = DispatchSemaphore(value: 0)
        let started2 = DispatchSemaphore(value: 0)
        Runtime.maintenanceQueue.async { started2.signal(); hold2.wait() }
        started2.wait()
        e.download("https://a")
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(f.launches.count, 0)
        XCTAssertTrue(e.state.isBusy)
        hold2.signal()
        let d2 = Date().addingTimeInterval(3)
        while f.launches.isEmpty && Date() < d2 { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertEqual(f.launches.count, 1)
    }

    func testInfoPlistExplainsFolderAccess() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let plist = try XCTUnwrap(NSDictionary(contentsOf: app.appendingPathComponent("Info.plist")))
        XCTAssertEqual(plist["NSDownloadsFolderUsageDescription"] as? String,
                       "Beat Key saves your MP3s to the Downloads folder.")
        for k in ["NSDesktopFolderUsageDescription", "NSDocumentsFolderUsageDescription"] {
            XCTAssertEqual(plist[k] as? String,
                           "Beat Key reads the audio files you choose to find their BPM and key.")
        }
    }
}
