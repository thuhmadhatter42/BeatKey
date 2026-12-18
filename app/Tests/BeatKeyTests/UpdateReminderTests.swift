import Sparkle
import XCTest
@testable import BeatKey

final class UpdateReminderTests: XCTestCase {
    private final class FakeNotifier: UpdateNotifying {
        var onClick: (() -> Void)?
        var posted: [String] = []
        var withdrawn = 0
        var failure: String?
        func post(title: String, body: String, failed: @escaping (String) -> Void) {
            posted.append(title)
            if let f = failure { failed(f) }
        }
        func withdraw() { withdrawn += 1 }
    }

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

    private func rig(active: Bool) -> (UpdaterLog, UpdateReminder, FakeNotifier, Counter) {
        let n = FakeNotifier()
        let r = UpdateReminder(notifier: n)
        let shown = Counter()
        r.show = { shown.n += 1 }
        return (UpdaterLog(reminder: r, appIsActive: { active }), r, n, shown)
    }

    private func scheduled(_ d: UpdaterLog, _ v: String = "0.1.92") {
        d.standardUserDriverWillHandleShowingUpdate(false, forUpdate: item(v), state: state)
    }

    func testTheDelegateOwnsShowingScheduledUpdates() {
        let (d, _, _, _) = rig(active: false)
        XCTAssertTrue(d.supportsGentleScheduledUpdateReminders)
        XCTAssertFalse(d.standardUserDriverShouldHandleShowingScheduledUpdate(item("0.1.92"), andInImmediateFocus: false))
        XCTAssertFalse(d.standardUserDriverShouldHandleShowingScheduledUpdate(item("0.1.92"), andInImmediateFocus: true))
    }

    func testBehindAnotherAppItNotifiesAndMarks() {
        let (d, r, n, shown) = rig(active: false)
        scheduled(d)
        XCTAssertEqual(n.posted, ["Beat Key 0.1.92 is ready"])
        XCTAssertEqual(r.pending, "0.1.92")
        XCTAssertEqual(shown.n, 0)
    }

    func testInFrontItShowsTheWindowAtOnceWithoutANotification() {
        let (d, r, n, shown) = rig(active: true)
        scheduled(d)
        XCTAssertEqual(shown.n, 1)
        XCTAssertTrue(n.posted.isEmpty)
        XCTAssertNil(r.pending)
    }

    func testAUserCheckIsLeftToSparkle() {
        let (d, r, n, shown) = rig(active: false)
        d.standardUserDriverWillHandleShowingUpdate(true, forUpdate: item("0.1.92"), state: state)
        XCTAssertTrue(n.posted.isEmpty)
        XCTAssertEqual(shown.n, 0)
        XCTAssertNil(r.pending)
    }

    func testClickingTheNotificationBringsUpTheWindow() {
        let (d, _, n, shown) = rig(active: false)
        scheduled(d)
        n.onClick?()
        XCTAssertEqual(shown.n, 1)
    }

    func testAttentionAndSessionEndClearTheMark() {
        let (d, r, n, _) = rig(active: false)
        scheduled(d)
        d.standardUserDriverDidReceiveUserAttention(forUpdate: item("0.1.92"))
        XCTAssertNil(r.pending)
        XCTAssertEqual(n.withdrawn, 1)
        scheduled(d)
        d.standardUserDriverWillFinishUpdateSession()
        XCTAssertNil(r.pending)
        XCTAssertEqual(n.withdrawn, 2)
    }

    func testADeniedNotificationIsLoggedAndTheMarkStays() {
        let (d, r, n, _) = rig(active: false)
        n.failure = "notifications are off for Beat Key"
        scheduled(d)
        XCTAssertTrue(logged.contains("ERROR") && logged.contains("notifications are off"), logged)
        XCTAssertEqual(r.pending, "0.1.92")
    }
}
