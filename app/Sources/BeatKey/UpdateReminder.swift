import Combine
import Foundation
import UserNotifications

protocol UpdateNotifying: AnyObject {
    var onClick: (() -> Void)? { get set }
    func post(title: String, body: String, failed: @escaping (String) -> Void)
    func withdraw()
}

final class SystemUpdateNotifier: NSObject, UpdateNotifying, UNUserNotificationCenterDelegate {
    private static let id = "beatkey.update-ready"
    var onClick: (() -> Void)?

    private var center: UNUserNotificationCenter? {
        Bundle.main.bundleURL.pathExtension == "app" ? UNUserNotificationCenter.current() : nil
    }

    func post(title: String, body: String, failed: @escaping (String) -> Void) {
        guard let center = center else { failed("not a bundled app"); return }
        center.delegate = self
        center.requestAuthorization(options: [.alert]) { granted, error in
            guard granted else { failed(error?.localizedDescription ?? "notifications are off for Beat Key"); return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: SystemUpdateNotifier.id, content: content, trigger: nil)) { error in
                if let error = error { failed(error.localizedDescription) }
            }
        }
    }

    func withdraw() {
        guard let center = center else { return }
        center.removeDeliveredNotifications(withIdentifiers: [SystemUpdateNotifier.id])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        DispatchQueue.main.async { self.onClick?() }
        completionHandler()
    }
}

final class UpdateReminder: ObservableObject {
    static let shared = UpdateReminder(notifier: SystemUpdateNotifier())

    @Published private(set) var pending: String?
    var show: () -> Void = {}
    private let notifier: UpdateNotifying

    init(notifier: UpdateNotifying) {
        self.notifier = notifier
        notifier.onClick = { [weak self] in self?.open() }
    }

    func remind(version: String) {
        pending = version
        AppLog.log("update reminder: Beat Key \(version) found while Beat Key is not in front; notification posted, menu-bar item marked")
        notifier.post(title: "\(Brand.name) \(version) is ready", body: "Click to see what's new and install it.") { reason in
            AppLog.shared.error("Updater", "update notification for \(version) not shown: \(reason)")
        }
    }

    func open() {
        AppLog.log("update reminder: update window asked for")
        show()
    }

    func clear() {
        guard pending != nil else { return }
        pending = nil
        notifier.withdraw()
    }
}
