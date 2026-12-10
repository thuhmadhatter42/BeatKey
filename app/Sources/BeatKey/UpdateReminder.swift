import Combine
import Foundation

final class UpdateReminder: ObservableObject {
    static let shared = UpdateReminder()

    @Published private(set) var pending: String?
    var show: () -> Void = {}

    func remind(version: String) {
        pending = version
        AppLog.log("update reminder: Beat Key \(version) found while Beat Key is not in front; menu-bar item marked (no notification)")
    }

    func open() {
        AppLog.log("update reminder: update window asked for")
        show()
    }

    func clear() {
        guard pending != nil else { return }
        pending = nil
        AppLog.log("update reminder: mark cleared")
    }
}
