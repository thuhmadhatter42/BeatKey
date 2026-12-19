import AppKit

final class PermissionEvents {
    static let changed = Notification.Name("com.jshriver.beatkey.permissions.changed")
    static let accessibilityTrust = Notification.Name("com.apple.accessibility.api")

    private let center: NotificationCenter
    private let distributed: NotificationCenter
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []

    init(center: NotificationCenter = .default, distributed: NotificationCenter = DistributedNotificationCenter.default()) {
        self.center = center
        self.distributed = distributed
    }

    deinit { stop() }

    var isListening: Bool { !tokens.isEmpty }

    static func announce(_ center: NotificationCenter = .default) {
        DispatchQueue.main.async { center.post(name: changed, object: nil) }
    }

    func start(window: NSWindow, fire: @escaping (String) -> Void) {
        stop()
        listen(center, NSApplication.didBecomeActiveNotification, nil, "app became active", fire)
        listen(center, NSWindow.didBecomeKeyNotification, window, "window became key", fire)
        listen(center, Self.changed, nil, "system answered or a permission changed", fire)
        listen(distributed, Self.accessibilityTrust, nil, "accessibility trust changed", fire)
    }

    func stop() {
        for (c, t) in tokens { c.removeObserver(t) }
        tokens = []
    }

    private func listen(_ c: NotificationCenter, _ name: Notification.Name, _ object: AnyObject?, _ event: String,
                        _ fire: @escaping (String) -> Void) {
        tokens.append((c, c.addObserver(forName: name, object: object, queue: .main) { _ in fire(event) }))
    }
}
