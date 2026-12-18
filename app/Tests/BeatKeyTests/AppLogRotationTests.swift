import Darwin
import XCTest
@testable import BeatKey

/// beatkey.log rotates at 5 MB to beatkey.1.log. The crash handler's pre-opened descriptor must follow the
/// live file: a crash after a rotation used to write its backtrace into beatkey.1.log, which the next
/// rotation deletes.
final class AppLogRotationTests: XCTestCase {
    func testRotationMovesTheCrashDescriptorToTheNewLiveFile() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("applog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let live = dir.appendingPathComponent("beatkey.log"), old = dir.appendingPathComponent("beatkey.1.log")
        try Data("first\n".utf8).write(to: live)
        var fd = open(live.path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        XCTAssertGreaterThanOrEqual(fd, 0)
        AppLog.rotate(live, to: old, crashFD: &fd)
        defer { if fd >= 0 { close(fd) } }
        let crash = Array("CRASH\n".utf8)
        XCTAssertEqual(write(fd, crash, crash.count), crash.count)
        XCTAssertEqual(try String(contentsOf: old, encoding: .utf8), "first\n")
        XCTAssertEqual(try String(contentsOf: live, encoding: .utf8), "CRASH\n", "the backtrace lands in the live file")
    }

    func testRotationWithNoCrashHandlerLeavesItOff() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("applog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let live = dir.appendingPathComponent("beatkey.log")
        try Data("x".utf8).write(to: live)
        var fd: Int32 = -1
        AppLog.rotate(live, to: dir.appendingPathComponent("beatkey.1.log"), crashFD: &fd)
        XCTAssertEqual(fd, -1)
    }
}
