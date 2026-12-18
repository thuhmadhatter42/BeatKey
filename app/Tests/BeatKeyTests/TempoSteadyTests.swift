import XCTest
@testable import BeatKey

final class TempoSteadyTests: XCTestCase {
    private func shown(_ readings: [Double], factor: TempoFactor = .one) -> [String?] {
        var s = TempoSteady()
        return readings.map { v in
            let r = Result(file: URL(fileURLWithPath: "/x"), name: "LIVE", bpm: "\((v * 10).rounded() / 10)", keys: [],
                           bpmExact: v, bpmSteady: s.feed(v))
            return Tempo.text(r, factor: factor)
        }
    }

    func testJitterAroundWholeShowsWhole() {
        let out = shown([120.04, 119.96, 120.05, 119.95, 120.03, 119.97, 120.2, 119.8, 120.05])
        XCTAssertEqual(Array(out.suffix(6)), Array(repeating: "120", count: 6))
    }

    func testRealDecimalTempoStaysDecimal() {
        let out = shown([92.45, 92.55, 92.5, 92.52, 92.48, 92.55]).compactMap { $0 }
        XCTAssertEqual(out.count, 6)
        for t in out {
            XCTAssertTrue(t.contains("."), t)
            XCTAssertEqual(Double(t)!, 92.5, accuracy: 0.06)
        }
    }

    func testRealTempoChangeShowsAtOnce() {
        let out = shown([120.04, 119.96, 120.05, 119.97, 124.02, 124.03, 123.98, 124.04, 123.97, 124.01])
        XCTAssertEqual(out[3], "120")
        XCTAssertEqual(Double(out[4]!)!, 124.02, accuracy: 0.001)
        XCTAssertEqual(out.last!, "124")
    }

    func testHysteresisDoesNotFlicker() {
        let out = shown([120.0, 120.0, 120.0, 120.0, 120.3, 119.7, 120.35, 119.65, 120.0])
        XCTAssertEqual(Array(out.suffix(5)), Array(repeating: "120", count: 5))
    }

    func testFactorsApplyToWholeAndHalfOdd() {
        XCTAssertEqual(shown([121, 121, 121, 121], factor: .double).last!, "242")
        XCTAssertEqual(shown([121, 121, 121, 121], factor: .half).last!, "60.5")
    }

    func testBadReadingIsIgnoredAndLogged() {
        var s = TempoSteady()
        for _ in 0..<4 { _ = s.feed(100.02) }
        XCTAssertEqual(s.feed(.nan), 100)
        XCTAssertEqual(s.whole, 100)
    }

    func testTrueValueIsNeverChanged() {
        var s = TempoSteady()
        var r = Result(file: URL(fileURLWithPath: "/x"), name: "LIVE", bpm: "120.0", keys: [], bpmExact: 120.04)
        for _ in 0..<4 { r.bpmSteady = s.feed(r.bpmExact) }
        XCTAssertEqual(r.bpmExact, 120.04)
        XCTAssertEqual(MidiExport.bpmValue(r), 120.04)
    }

    func testSteadyCarriesThroughRespelled() {
        var r = Result(file: URL(fileURLWithPath: "/x"), name: "LIVE", bpm: "120.0", keys: [("C", 80)], bpmExact: 120.04)
        r.bpmSteady = 120
        XCTAssertEqual(r.respelled(choice: nil).bpmSteady, 120)
    }
}
