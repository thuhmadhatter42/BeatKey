import AppKit
import CoreGraphics
import ScreenCaptureKit

let mode = CommandLine.arguments.dropFirst().first ?? "cg"

func say(_ s: String) {
    NSLog("PermsProbe: %@", s)
    let url = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/PermsProbe.log")
    let line = "\(Date()) \(s)\n"
    if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(line.data(using: .utf8)!); h.closeFile() }
    else { try? line.write(to: url, atomically: true, encoding: .utf8) }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        say("launched, bundle \(Bundle.main.bundleIdentifier ?? "-"), mode \(mode), preflight \(CGPreflightScreenCaptureAccess())")
        switch mode {
        case "sck":
            SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
                say("SCShareableContent: displays \(content?.displays.count ?? -1), error \(error.map { "\($0)" } ?? "none")")
            }
        default:
            say("CGRequestScreenCaptureAccess returned \(CGRequestScreenCaptureAccess())")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) {
            say("30 s later: preflight \(CGPreflightScreenCaptureAccess()); quitting")
            NSApp.terminate(nil)
        }
    }
}

let app = NSApplication.shared
let d = Delegate()
app.delegate = d
app.setActivationPolicy(.regular)
app.run()
