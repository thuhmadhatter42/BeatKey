import XCTest
@testable import BeatKey

final class ChordDragEndTests: XCTestCase {
    private let cell = CGRect(x: 10, y: 750, width: 300, height: 50)

    func testAScreenPointFlipsToTopLeftOriginAroundThePrimaryScreen() {
        XCTAssertEqual(ChordDragGeometry.globalPoint(fromScreen: CGPoint(x: 100, y: 850), primaryHeight: 900),
                       CGPoint(x: 100, y: 50))
        XCTAssertEqual(ChordDragGeometry.globalPoint(fromScreen: CGPoint(x: -20, y: 0), primaryHeight: 900),
                       CGPoint(x: -20, y: 900))
    }

    func testAScreenRectTakesItsTopEdgeFromItsMaxY() {
        XCTAssertEqual(ChordDragGeometry.globalRect(fromScreen: CGRect(x: 10, y: 100, width: 300, height: 50), primaryHeight: 900),
                       cell)
    }

    func testAPointInsideTheCellOnScreenStaysInsideTheCellAfterConversion() {
        let screen = CGPoint(x: 20, y: 125)
        let global = ChordDragGeometry.globalPoint(fromScreen: screen, primaryHeight: 900)
        XCTAssertEqual(global, CGPoint(x: 20, y: 775))
        XCTAssertTrue(cell.contains(global))
    }

    func testEscapeCancelsWhereverTheDragEnded() {
        XCTAssertEqual(DragEnd.decide(at: CGPoint(x: 1200, y: 850), from: cell, escaped: true), .cancelled)
        XCTAssertEqual(DragEnd.decide(at: CGPoint(x: 20, y: 775), from: cell, escaped: true), .cancelled)
        XCTAssertEqual(DragEnd.decide(at: CGPoint(x: 1200, y: 850), from: nil, escaped: true), .cancelled)
    }

    func testADropBackOnTheSourceWindowWritesNothing() {
        XCTAssertEqual(DragEnd.decide(at: CGPoint(x: 20, y: 775), from: cell, escaped: false), .ownWindow)
    }

    func testADropElsewhereIsHandedToTheWriter() {
        XCTAssertEqual(DragEnd.decide(at: CGPoint(x: 1200, y: 850), from: cell, escaped: false), .dropped(CGPoint(x: 1200, y: 850)))
        XCTAssertEqual(DragEnd.decide(at: CGPoint(x: 1200, y: 850), from: nil, escaped: false), .dropped(CGPoint(x: 1200, y: 850)))
    }
}
