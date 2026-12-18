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

    func testJitterAcrossWholeWithinFiveHundredthsShowsWhole() {
        XCTAssertEqual(shown([143.96, 144.03, 143.98, 144.04]).last!, "144")
        let out = shown([120.04, 119.96, 120.05, 119.95, 120.03, 119.97, 120.02, 119.98])
        XCTAssertEqual(Array(out.suffix(5)), Array(repeating: "120", count: 5))
    }

    func testChampSequenceNeverRounds() {
        let champ = [143.82, 143.76, 143.84, 144.10, 144.24, 144.41, 144.40, 144.24, 143.74, 143.83, 143.84, 143.85, 143.83, 143.84, 143.83, 143.84, 143.82, 143.83, 143.82, 143.77, 145.28, 145.31, 143.58, 143.70, 143.76, 143.83, 143.77, 143.84, 143.83, 143.81, 143.80, 143.82, 143.93, 143.95, 143.89, 143.85, 143.70, 143.77, 143.86, 143.93, 143.87, 143.71, 143.66, 143.73, 143.80, 143.86, 143.87, 143.82, 143.83, 143.82, 143.81, 143.77, 143.85, 143.92, 143.93, 143.88, 143.91, 143.82, 143.75, 143.61, 144.64, 144.71, 144.65, 143.52, 143.81, 143.85, 143.77, 143.96, 143.81, 143.81, 143.89, 143.57, 143.54, 144.37, 143.92, 144.07, 143.94, 143.67, 143.68, 143.72, 143.68, 143.76, 143.96, 144.03, 143.91, 143.84, 143.77, 143.72, 143.77, 143.76, 143.79, 143.80, 143.84, 143.83, 143.85, 143.84, 143.83, 143.83, 143.84, 143.81, 143.84, 143.88, 143.87, 143.89, 143.86, 143.84, 143.77, 143.73, 143.84, 143.80, 143.83, 143.84, 143.81, 143.76, 143.82, 143.88, 143.92, 143.88, 143.90, 143.75, 143.72, 143.80, 143.82, 143.77, 143.84, 143.79]
        for t in shown(champ) {
            XCTAssertNotEqual(t, "144")
            XCTAssertTrue(t!.contains("."), t!)
        }
        XCTAssertEqual(shown(champ).last!, "143.79")
    }

    func testSteadyOnOneSideOfWholeDoesNotRound() {
        XCTAssertEqual(shown([144.02, 144.04, 144.01, 144.03]).last!, "144.03")
        XCTAssertEqual(shown([143.97, 143.99, 143.96, 143.98]).last!, "143.98")
    }

    func testOutsideFiveHundredthsDoesNotRound() {
        XCTAssertEqual(shown([120.2, 119.8, 120.04, 119.96]).last!, "119.96")
        XCTAssertEqual(shown([143.96, 144.03, 143.98, 144.07]).last!, "144.07")
    }

    func testRealTempoChangeShowsAtOnce() {
        let out = shown([120.04, 119.96, 120.05, 119.97, 124.02, 124.03, 123.98, 124.04, 123.97, 124.01])
        XCTAssertEqual(out[3], "120")
        XCTAssertEqual(Double(out[4]!)!, 124.02, accuracy: 0.001)
        XCTAssertEqual(out.last!, "124")
    }

    func testFactorsApplyToWholeAndHalfOdd() {
        XCTAssertEqual(shown([121.02, 120.98, 121.03, 120.97], factor: .double).last!, "242")
        XCTAssertEqual(shown([121.02, 120.98, 121.03, 120.97], factor: .half).last!, "60.5")
    }

    func testBadReadingIsIgnoredAndLogged() {
        var s = TempoSteady()
        for v in [100.02, 99.98, 100.03, 99.97] { _ = s.feed(v) }
        XCTAssertEqual(s.feed(.nan), 100)
        XCTAssertEqual(s.whole, 100)
    }

    func testTrueValueIsNeverChanged() {
        var s = TempoSteady()
        var r = Result(file: URL(fileURLWithPath: "/x"), name: "LIVE", bpm: "120.0", keys: [], bpmExact: 120.04)
        for v in [120.04, 119.96, 120.03, 119.97] { r.bpmSteady = s.feed(v) }
        XCTAssertEqual(r.bpmExact, 120.04)
        XCTAssertEqual(MidiExport.bpmValue(r), 120.04)
    }

    func testSteadyCarriesThroughRespelled() {
        var r = Result(file: URL(fileURLWithPath: "/x"), name: "LIVE", bpm: "120.0", keys: [("C", 80)], bpmExact: 120.04)
        r.bpmSteady = 120
        XCTAssertEqual(r.respelled(choice: nil).bpmSteady, 120)
    }
}
