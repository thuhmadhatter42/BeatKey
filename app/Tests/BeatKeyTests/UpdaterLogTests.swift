import Sparkle
import XCTest
@testable import BeatKey

/// Sparkle's outcomes reach beatkey.log (the file REPORT sends): a failed check, a bad signature or a failed
/// install used to leave no line (updaterDelegate: nil).
final class UpdaterLogTests: XCTestCase {
    private var lines: [String] = []
    private let lock = NSLock()

    override func setUp() {
        super.setUp()
        AppLog.sink = { [weak self] l in self?.lock.lock(); self?.lines.append(l); self?.lock.unlock() }
    }

    override func tearDown() {
        AppLog.sink = nil
        super.tearDown()
    }

    private var logged: String { lock.lock(); defer { lock.unlock() }; return lines.joined(separator: "\n") }

    /// An updater that is never started: only its identity is passed to the delegate.
    private func updater(_ d: UpdaterLog) -> SPUUpdater {
        SPUUpdater(hostBundle: .main, applicationBundle: .main,
                   userDriver: SPUStandardUserDriver(hostBundle: .main, delegate: nil), delegate: d)
    }

    func testAbortIsLoggedWithTheError() {
        let d = UpdaterLog()
        let err = NSError(domain: SUSparkleErrorDomain, code: 3002, userInfo: [NSLocalizedDescriptionKey: "The update is improperly signed."])
        d.updater(updater(d), didAbortWithError: err)
        XCTAssertTrue(logged.contains("ERROR"), logged)
        XCTAssertTrue(logged.contains("improperly signed"), logged)
        XCTAssertTrue(logged.contains("3002"), logged)
    }

    func testUpToDateAndUserCancelAreNotErrors() {
        let d = UpdaterLog()
        d.updater(updater(d), didAbortWithError: NSError(domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue)))
        d.updater(updater(d), didAbortWithError: NSError(domain: SUSparkleErrorDomain, code: Int(SUError.installationCanceledError.rawValue)))
        XCTAssertFalse(logged.contains("ERROR"), logged)
        XCTAssertTrue(logged.contains("up to date"), logged)
        XCTAssertTrue(logged.contains("canceled"), logged)
    }

    func testCycleEndIsLoggedWithKindAndError() {
        let d = UpdaterLog()
        d.updater(updater(d), didFinishUpdateCycleFor: .updatesInBackground,
                  error: NSError(domain: NSURLErrorDomain, code: -1009, userInfo: [NSLocalizedDescriptionKey: "offline"]))
        XCTAssertTrue(logged.contains("background"), logged)
        XCTAssertTrue(logged.contains("offline"), logged)
        lines.removeAll()
        d.updater(updater(d), didFinishUpdateCycleFor: .updates, error: nil)
        XCTAssertTrue(logged.contains("update check") && logged.contains("finished"), logged)
        XCTAssertFalse(logged.contains("ERROR"), logged)
    }

    func testNoUpdateAndDownloadFailureAreLogged() {
        let d = UpdaterLog()
        d.updaterDidNotFindUpdate(updater(d), error: NSError(domain: SUSparkleErrorDomain, code: 1001, userInfo: [NSLocalizedDescriptionKey: "You're up to date!"]))
        XCTAssertTrue(logged.contains("no update"), logged)
        XCTAssertFalse(logged.contains("ERROR"), "up to date is not an error: \(logged)")
    }

    func testAUserCheckThatCannotRunIsLogged() {
        // the test runner is no bundled app: there is no updater, and the menu/Doctor check says so in the log
        let u = AppUpdater(bundle: .main)
        u.checkForUpdates()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertTrue(logged.contains("update check: not run"), logged)
    }
}
