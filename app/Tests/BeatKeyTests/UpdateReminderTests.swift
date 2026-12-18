import Sparkle
import XCTest
@testable import BeatKey

final class UpdateReminderTests: XCTestCase {
    private final class Counter { var n = 0 }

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

    private var state: SPUUserUpdateState {
        (NSClassFromString("SPUUserUpdateState") as! NSObject.Type).init() as! SPUUserUpdateState
    }

    private func item(_ version: String) -> SUAppcastItem {
        SUAppcastItem(dictionary: ["sparkle:version": version, "sparkle:shortVersionString": version,
                                   "enclosure": ["url": "https://example.com/a.zip", "length": "1", "type": "application/octet-stream"]])!
    }

    private func rig(active: Bool) -> (UpdaterLog, UpdateReminder, Counter) {
        let r = UpdateReminder()
        let shown = Counter()
        r.show = { shown.n += 1 }
        return (UpdaterLog(reminder: r, appIsActive: { active }), r, shown)
    }

    private func scheduled(_ d: UpdaterLog, _ v: String = "0.1.92") {
        d.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item(v), state: state)
    }

    func testTheDelegateOwnsShowingScheduledUpdates() {
        let (d, _, _) = rig(active: false)
        XCTAssertTrue(d.supportsGentleScheduledUpdateReminders)
        XCTAssertFalse(d.standardUserDriverShouldHandleShowingScheduledUpdate(item("0.1.92"), andInImmediateFocus: false))
        XCTAssertFalse(d.standardUserDriverShouldHandleShowingScheduledUpdate(item("0.1.92"), andInImmediateFocus: true))
    }

    func testBehindAnotherAppItOnlyMarksTheMenuBar() {
        let (d, r, shown) = rig(active: false)
        scheduled(d)
        XCTAssertEqual(r.pending, "0.1.92")
        XCTAssertEqual(shown.n, 0)
        XCTAssertTrue(logged.contains("menu-bar item marked (no notification)"), logged)
    }

    func testInFrontItShowsTheWindowAtOnce() {
        let (d, r, shown) = rig(active: true)
        scheduled(d)
        XCTAssertEqual(shown.n, 1)
        XCTAssertNil(r.pending)
    }

    func testAUserCheckIsLeftToSparkle() {
        let (d, r, shown) = rig(active: false)
        d.standardUserDriverWillHandleShowingUpdate(true, forUpdate: item("0.1.92"), state: state)
        XCTAssertEqual(shown.n, 0)
        XCTAssertNil(r.pending)
    }

    func testAttentionAndSessionEndClearTheMark() {
        let (d, r, _) = rig(active: false)
        scheduled(d)
        d.standardUserDriverDidReceiveUserAttention(forUpdate: item("0.1.92"))
        XCTAssertNil(r.pending)
        scheduled(d)
        d.standardUserDriverWillFinishUpdateSession()
        XCTAssertNil(r.pending)
    }

    func testNothingInTheAppAsksForNotifications() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources").standardized
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        XCTAssertGreaterThan(files.count, 50)
        for f in files {
            let text = try String(contentsOf: f, encoding: .utf8)
            for banned in ["UserNotifications", "UNUserNotificationCenter", "requestAuthorization", "NSUserNotification"] {
                XCTAssertFalse(text.contains(banned), "\(f.lastPathComponent) uses \(banned)")
            }
        }
    }
}
