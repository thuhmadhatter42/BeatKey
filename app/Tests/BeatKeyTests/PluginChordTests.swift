import XCTest
@testable import BeatKey
import BeatKeyShared

final class PluginChordTests: XCTestCase {
    private var handler: (([AnyHashable: Any]?) -> Void)?
    private var copied: [(ClipChord, Int)] = []
    private var dropped: [(ClipChord, CGPoint)] = []
    private var lines: [String] = []

    override func setUp() {
        super.setUp()
        AppLog.sink = { [weak self] in self?.lines.append($0) }
    }

    override func tearDown() {
        AppLog.sink = nil
        super.tearDown()
    }

    private func listen() -> PluginChordListener {
        let l = PluginChordListener(transport: .init(post: { _, _ in }, observe: { _, h in self.handler = h }),
                                    copied: { self.copied.append(($0, $1)) }, dropped: { self.dropped.append(($0, $1)) })
        l.install()
        return l
    }

    func testAChordCopiedInThePluginIsArmedWithItsClipboard() {
        let l = listen()
        handler?(PluginChord.Message(move: .copied, notes: [57, 61, 64], bars: 2, clipboard: 41).userInfo)
        XCTAssertEqual(copied.map(\.0), [ClipChord(notes: [57, 61, 64], bars: 2)])
        XCTAssertEqual(copied.map(\.1), [41])
        XCTAssertTrue(dropped.isEmpty)
        withExtendedLifetime(l) {}
    }

    func testAChordDroppedFromThePluginArrivesWithItsDropPoint() {
        let l = listen()
        handler?(PluginChord.Message(move: .dropped, notes: [60], bars: 1, at: CGPoint(x: 10, y: 20)).userInfo)
        XCTAssertEqual(dropped.map(\.1), [CGPoint(x: 10, y: 20)])
        XCTAssertTrue(copied.isEmpty)
        withExtendedLifetime(l) {}
    }

    func testWhatIsNotAChordIsRefusedWithOneLine() {
        let l = listen()
        let good = PluginChord.Message(move: .copied, notes: [60], bars: 1).userInfo
        let bad: [[AnyHashable: Any]] = [[:], good.merging(["notes": [200]]) { $1 }, good.merging(["notes": [Int]()]) { $1 },
                                         good.merging(["bars": 0]) { $1 }, good.merging(["move": "thrown"]) { $1 }, good.merging(["proto": 1]) { $1 }, good.merging(["move": "dropped"]) { $1 }]
        bad.forEach { handler?($0) }
        XCTAssertTrue(copied.isEmpty && dropped.isEmpty)
        XCTAssertEqual(lines.filter { $0.contains("ERROR plug-in chord refused") }.count, bad.count)
        withExtendedLifetime(l) {}
    }
}
