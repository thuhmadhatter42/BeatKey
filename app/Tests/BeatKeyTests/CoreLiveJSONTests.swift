import CBeatKey
import XCTest
@testable import BeatKey

/// SnapshotLines.json is the one place a stream line becomes text: a line it cannot write is said in
/// beatkey.log, never dropped silently into "{}".
final class CoreLiveJSONTests: XCTestCase {
    func testAnUnwritableLineIsLogged() {
        var lines: [String] = []
        AppLog.sink = { lines.append($0) }
        defer { AppLog.sink = nil }
        XCTAssertEqual(SnapshotLines.json(["event": "silence", "db": Double.nan]), "{}")
        XCTAssertTrue(lines.contains { $0.contains("listen: a stream line could not be written as JSON") && $0.contains("silence") },
                      "no log line for the refused line: \(lines)")
    }

    func testAWritableLineLogsNothing() {
        var lines: [String] = []
        AppLog.sink = { lines.append($0) }
        defer { AppLog.sink = nil }
        XCTAssertEqual(SnapshotLines.json(["event": "reset"]), #"{"event":"reset"}"#)
        XCTAssertTrue(lines.isEmpty, "\(lines)")
    }
}
