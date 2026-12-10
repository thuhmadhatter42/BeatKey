import AppKit

final class AppQuitWatch {
    private let observer: NSObjectProtocol

    init(_ bundleID: String, onQuit: @escaping () -> Void) {
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == bundleID { onQuit() }
        }
    }

    deinit { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
}
