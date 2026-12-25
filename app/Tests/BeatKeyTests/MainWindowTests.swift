import Foundation
import XCTest
@testable import BeatKey

final class MainWindowTests: XCTestCase {
    private static let bundleID = "com.jshriver.beatkey.windowtest"

    func testTheWindowIsAlwaysAsWideAsItsFace() throws {
        let closed = Int(FaceplateFace.size(.app, advanced: false).width)
        let open = Int(FaceplateFace.size(.app, advanced: true).width)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("beatkey-window-\(UUID().uuidString)")
        defer {
            UserDefaults.standard.removePersistentDomain(forName: MainWindowTests.bundleID)
            try? FileManager.default.removeItem(at: dir)
        }
        UserDefaults.standard.removePersistentDomain(forName: MainWindowTests.bundleID)
        let probe = try buildProbe(in: dir)
        let widths = ["CLOSED": "\(closed)", "OPEN": "\(open)"]

        XCTAssertEqual(try launch(probe, widths, steps: "open,closed,open"),
                       ["start \(closed) max \(closed)", "open \(open) max \(open)",
                        "closed \(closed) max \(closed)", "open \(open) max \(open)"],
                       "first start with no saved window, then Advanced open, closed and open again")
        XCTAssertEqual(try launch(probe, widths, steps: ""), ["start \(closed) max \(closed)"],
                       "a saved wide window must not keep its width with Advanced closed")
    }

    private func buildProbe(in dir: URL) throws -> URL {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let macOS = dir.appendingPathComponent("Probe.app/Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleExecutable": "Probe", "CFBundleIdentifier": MainWindowTests.bundleID,
                                   "CFBundlePackageType": "APPL", "LSUIElement": true]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: dir.appendingPathComponent("Probe.app/Contents/Info.plist"))
        let source = dir.appendingPathComponent("Probe.swift")
        try MainWindowTests.probeSource.write(to: source, atomically: true, encoding: .utf8)
        #if arch(arm64)
        let target = "arm64-apple-macos12"
        #else
        let target = "x86_64-apple-macos12"
        #endif
        let binary = macOS.appendingPathComponent("Probe")
        _ = try run("/usr/bin/xcrun", ["swiftc", "-parse-as-library", "-target", target,
                                       app.appendingPathComponent("Sources/BeatKey/MainWindow.swift").path,
                                       source.path, "-o", binary.path])
        return binary
    }

    private func launch(_ probe: URL, _ widths: [String: String], steps: String) throws -> [String] {
        var env = ProcessInfo.processInfo.environment
        env.merge(widths) { _, new in new }
        env["STEPS"] = steps
        return try run(probe.path, [], environment: env).split(separator: "\n").map(String.init)
    }

    private func run(_ path: String, _ arguments: [String], environment: [String: String]? = nil) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        if let environment = environment { process.environment = environment }
        let out = Pipe(), errors = Pipe()
        process.standardOutput = out
        process.standardError = errors
        try process.run()
        let deadline = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: deadline)
        let output = out.fileHandleForReading.readDataToEndOfFile()
        let failure = errors.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        deadline.cancel()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "MainWindowTests", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: String(decoding: failure, as: UTF8.self)])
        }
        return String(decoding: output, as: UTF8.self)
    }

    private static let probeSource = """
    import AppKit
    import SwiftUI

    let env = ProcessInfo.processInfo.environment

    final class Invisible: NSView {
        override func viewWillMove(toWindow window: NSWindow?) {
            window?.alphaValue = 0
            window?.ignoresMouseEvents = true
            window?.styleMask.remove(.resizable)
            window?.styleMask.insert(.fullSizeContentView)
        }
    }

    struct Hide: NSViewRepresentable {
        func makeNSView(context: Context) -> Invisible { Invisible() }
        func updateNSView(_ view: Invisible, context: Context) {}
    }

    struct Face: View {
        @State private var advanced = false

        var body: some View {
            Color.black
                .frame(width: CGFloat(Double(env[advanced ? "OPEN" : "CLOSED"]!)!), height: 600)
                .background(Hide())
                .onAppear { step("start", then: env["STEPS"]!.split(separator: ",").map(String.init)) }
        }

        private func step(_ name: String, then rest: [String]) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                let window = NSApp.windows.first { $0.styleMask.contains(.titled) }!
                let widest = window.contentMaxSize.width > 100_000 ? "unbounded" : "\\(Int(window.contentMaxSize.width))"
                print("\\(name) \\(Int(window.contentView!.frame.width)) max \\(widest)")
                fflush(stdout)
                guard let next = rest.first else { exit(0) }
                advanced = next == "open"
                step(next, then: Array(rest.dropFirst()))
            }
        }
    }

    @main
    struct Probe: App {
        var body: some Scene {
            MainWindow { Face() }
        }
    }
    """
}
