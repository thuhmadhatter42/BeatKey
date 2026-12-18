import XCTest
@testable import BeatKey

final class AutoTuneSendTests: XCTestCase {
    func testOriginalSampleBytes() {
        let want = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\r\n\r\n<PROPERTIES>\r\n  <VALUE name=\"KeyClass\" val=\"11\"/>\r\n  <VALUE name=\"KeyType\" val=\"1\"/>\r\n  <VALUE name=\"ReferencePitch\" val=\"450\"/>\r\n  <VALUE name=\"TempoBPM\" val=\"-1\"/>\r\n</PROPERTIES>\r\n"
        XCTAssertEqual(AutoTuneSend.contents(pitchClass: 11, minor: true, referencePitch: 450), want)
        XCTAssertEqual(want.utf8.count, 224)
    }

    func testAll24Keys() {
        let names = ["C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]
        for (i, n) in names.enumerated() {
            for minor in [false, true] {
                let k = KeyNames.parse(n + (minor ? "m" : ""))
                XCTAssertEqual(k?.pitchClass, i, n)
                XCTAssertEqual(k?.minor, minor, n)
                let s = AutoTuneSend.contents(pitchClass: i, minor: minor, referencePitch: 440)
                XCTAssertTrue(s.contains("name=\"KeyClass\" val=\"\(i)\""))
                XCTAssertTrue(s.contains("name=\"KeyType\" val=\"\(minor ? 1 : 0)\""))
            }
        }
        XCTAssertEqual(KeyNames.parse("C#m")?.pitchClass, 1)
        XCTAssertEqual(KeyNames.parse("G#m")?.pitchClass, 8)
        XCTAssertNil(KeyNames.parse("H"))
    }

    func testWriteAtomicCreatesDirAndCRLF() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("atk-\(UUID().uuidString)")
        let dir = root.appendingPathComponent("Temp")
        let url = dir.appendingPathComponent("Auto-Key.handoff")
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNoThrow(try AutoTuneSend.write(key: "Ebm", referencePitch: 442.5, to: url))
        XCTAssertNoThrow(try AutoTuneSend.write(key: "F#", referencePitch: 440, to: url))
        let s = try String(contentsOf: url)
        XCTAssertTrue(s.contains("name=\"KeyClass\" val=\"6\"") && s.contains("name=\"KeyType\" val=\"0\""))
        XCTAssertTrue(s.contains("\r\n"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path), ["Auto-Key.handoff"])
        XCTAssertThrowsError(try AutoTuneSend.write(key: "nope", referencePitch: 440, to: url)) { e in
            XCTAssertTrue("\(e)".contains("\"nope\" is not a key"), "\(e)")
        }
    }

    /// The failure carries its real reason to the caller (the app's AppLog line, the plug-in's beatkey.log line).
    func testAWriteThatFailsSaysWhy() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("atk-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("a file, not a folder".utf8).write(to: root)
        let url = root.appendingPathComponent("Temp/Auto-Key.handoff")
        XCTAssertThrowsError(try AutoTuneSend.write(key: "C", referencePitch: 440, to: url)) { e in
            let why = "\(e)"
            XCTAssertTrue(why.contains(url.path) && why.count > url.path.count + 20, "names the file and the OS's reason: \(why)")
        }
    }

    func testSendAllLogsTheReason() {
        var lines: [String] = []
        AppLog.sink = { lines.append($0) }
        defer { AppLog.sink = nil }
        XCTAssertFalse(AutoTuneSend.sendAll(key: "nope", referencePitch: 440))
        XCTAssertTrue(lines.contains { $0.contains("send to auto-tune nope") && $0.contains("is not a key") }, lines.joined(separator: "\n"))
    }
}
