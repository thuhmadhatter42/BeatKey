import XCTest
@testable import BeatKey

final class YtDlpRepairTests: XCTestCase {
    struct Boom: Error, CustomStringConvertible { var description: String { "disk full" } }
    final class Counter { var n = 0 }

    var tmp: URL!
    var rt: Runtime!
    var logged: [String] = []

    override func setUp() {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("beatkey-repair-\(UUID().uuidString)")
        rt = Runtime(root: tmp.appendingPathComponent("runtime"), arch: "arm64",
                     support: tmp.appendingPathComponent("support"), osMajor: 14)
        logged = []
        AppLog.sink = { [weak self] l in self?.logged.append(l) }
    }

    override func tearDown() {
        AppLog.sink = nil
        try? FileManager.default.removeItem(at: tmp)
    }

    var stampWritten: Bool { FileManager.default.fileExists(atPath: rt.stamp.path) }

    func doctor(_ r: FakeRunner, refetch: @escaping () throws -> Void) -> Doctor {
        Doctor(runtime: rt, runner: r, refetch: { _ in try refetch() }, installed: { _ in true }, downloadsWritable: { true })
    }

    func testFineNoRefetchStampWritten() throws {
        let r = FakeRunner()
        r.answers["yt-dlp --version"] = [(0, "2026.10.26\n")]
        let n = Counter()
        let out = try rt.repairYtDlp(runner: r, refetch: { n.n += 1 })
        XCTAssertEqual(out, YtDlpRepair(restored: false, before: "2026.10.26", after: "2026.10.26"))
        XCTAssertEqual(n.n, 0)
        XCTAssertEqual(r.calls, ["yt-dlp --version", "yt-dlp -U", "yt-dlp --version"])
        XCTAssertTrue(stampWritten)
        XCTAssertFalse(rt.needsWeeklyUpgrade)

        let r2 = FakeRunner(); r2.answers["yt-dlp --version"] = [(0, "2026.10.26\n")]
        XCTAssertEqual(doctor(r2, refetch: {}).run { _ in },
                       DoctorReport(outcome: .ok, title: "DOCTOR OK", line: "YT-DLP 2026.10.26 · ALL CHECKS PASSED"))
    }

    func testMissingThenRestored() throws {
        let r = FakeRunner()
        r.answers["yt-dlp --version"] = [(-1, "no such file"), (0, "2026.08.19")]
        let n = Counter()
        let out = try rt.repairYtDlp(runner: r, refetch: { n.n += 1 })
        XCTAssertEqual(out, YtDlpRepair(restored: true, before: nil, after: "2026.08.19"))
        XCTAssertEqual(n.n, 1)
        XCTAssertEqual(r.calls, ["yt-dlp --version", "yt-dlp -U", "yt-dlp --version"])
        XCTAssertTrue(stampWritten)
        XCTAssertTrue(logged.contains { $0.contains("getting a fresh copy from its GitHub release") })

        let r2 = FakeRunner(); r2.answers["yt-dlp --version"] = [(-1, ""), (0, "2026.08.19")]
        XCTAssertEqual(doctor(r2, refetch: {}).run { _ in },
                       DoctorReport(outcome: .fixed, title: "DOCTOR FIXED IT", line: "RESTORED YT-DLP · YT-DLP 2026.08.19"))
    }

    func testUpgradeBreaksItRefetchRestores() throws {
        let r = FakeRunner()
        r.answers["yt-dlp --version"] = [(0, "2026.10.01"), (1, ""), (1, ""), (0, "2026.10.01")]
        let n = Counter()
        let out = try rt.repairYtDlp(runner: r, refetch: { n.n += 1 })
        XCTAssertEqual(out, YtDlpRepair(restored: true, before: "2026.10.01", after: "2026.10.01"))
        XCTAssertEqual(n.n, 1)
        XCTAssertEqual(r.calls, ["yt-dlp --version", "yt-dlp -U", "yt-dlp --version",
                                 "codesign -s", "yt-dlp --version", "yt-dlp --version"])
        XCTAssertTrue(stampWritten)

        let r2 = FakeRunner()
        r2.answers["yt-dlp --version"] = [(0, "2026.10.01"), (1, ""), (1, ""), (0, "2026.10.01")]
        XCTAssertEqual(doctor(r2, refetch: {}).run { _ in },
                       DoctorReport(outcome: .fixed, title: "DOCTOR FIXED IT", line: "RESTORED YT-DLP · YT-DLP 2026.10.01"))
    }

    func testUpgradeBlockedAdHocSignFixesIt() throws {
        let r = FakeRunner()
        r.answers["yt-dlp --version"] = [(0, "2026.10.01"), (-1, "Killed: 9"), (0, "2026.10.26")]
        let n = Counter()
        let out = try rt.repairYtDlp(runner: r, refetch: { n.n += 1 })
        XCTAssertEqual(out, YtDlpRepair(restored: false, before: "2026.10.01", after: "2026.10.26"))
        XCTAssertEqual(n.n, 0)
        XCTAssertTrue(logged.contains { $0.contains("ad-hoc signing") })

        let r2 = FakeRunner()
        r2.answers["yt-dlp --version"] = [(0, "2026.10.01"), (-1, "Killed: 9"), (0, "2026.10.26")]
        XCTAssertEqual(doctor(r2, refetch: {}).run { _ in },
                       DoctorReport(outcome: .ok, title: "DOCTOR OK", line: "YT-DLP UPDATED TO 2026.10.26 · ALL CHECKS PASSED"))
    }

    func testNothingWorksSurfacedToBothCallers() {
        let r = FakeRunner()
        r.answers["yt-dlp --version"] = [(-2, "timed out")]
        XCTAssertThrowsError(try rt.repairYtDlp(runner: r, refetch: {})) { e in
            XCTAssertEqual(e as? YtDlpRepairError, .wontRun)
        }
        XCTAssertFalse(stampWritten)
        XCTAssertTrue(logged.contains { $0.contains("yt-dlp still does not run; downloads will fail") })

        let r2 = FakeRunner(); r2.answers["yt-dlp --version"] = [(-2, "timed out")]
        let rep = doctor(r2, refetch: {}).run { _ in }
        XCTAssertEqual(rep, DoctorReport(outcome: .failed, title: "DOCTOR FOUND A PROBLEM",
                                         line: Doctor.ytdlpProblem))
    }

    func testRefetchThrowingIsReported() {
        let r = FakeRunner()
        r.answers["yt-dlp --version"] = [(-1, "")]
        XCTAssertThrowsError(try rt.repairYtDlp(runner: r, refetch: { throw Boom() })) { e in
            XCTAssertEqual(e as? YtDlpRepairError, .refetchFailed("disk full"))
        }
        XCTAssertEqual(r.calls, ["yt-dlp --version"])
        XCTAssertFalse(stampWritten)
        XCTAssertTrue(logged.contains { $0.contains("getting a fresh copy failed: disk full") })

        let r2 = FakeRunner(); r2.answers["yt-dlp --version"] = [(-1, "")]
        let rep = doctor(r2, refetch: { throw Boom() }).run { _ in }
        XCTAssertEqual(rep.outcome, .failed)
        XCTAssertEqual(rep.line, Doctor.ytdlpProblem)
    }
}
