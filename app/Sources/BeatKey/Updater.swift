import Combine
import Foundation
import Sparkle
import SwiftUI

final class AppUpdater: ObservableObject {
    @Published private(set) var canCheck = false
    private let controller: SPUStandardUpdaterController?
    private let log: UpdaterLog

    init(bundle: Bundle = .main) {
        log = UpdaterLog()
        guard AppUpdater.isUpdatable(bundle: bundle) else { controller = nil; return }
        let c = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: log, userDriverDelegate: log)
        controller = c
        log.reminder.show = { c.updater.checkForUpdates() }
        c.updater.publisher(for: \.canCheckForUpdates).receive(on: DispatchQueue.main).assign(to: &$canCheck)
    }

    static func isUpdatable(bundle: Bundle) -> Bool {
        bundle.bundleURL.pathExtension == "app" && bundle.object(forInfoDictionaryKey: "SUFeedURL") is String
    }

    private var launchCheck: AnyCancellable?

    func checkInBackgroundAtLaunch() {
        guard launchCheck == nil else { return }
        guard let c = controller else {
            AppLog.log("update check: no updater (not a bundled app with a feed); launch check skipped")
            return
        }
        let launched = Date()
        launchCheck = c.updater.publisher(for: \.canCheckForUpdates).filter { $0 }.first()
            .receive(on: DispatchQueue.main)
            .sink { _ in
                if let last = c.updater.lastUpdateCheckDate, last >= launched { return }
                AppLog.log("update check: launch check (Sparkle, in the background)")
                c.updater.checkForUpdatesInBackground()
            }
    }

    func checkForUpdates() {
        DispatchQueue.main.async {
            guard let c = self.controller else {
                AppLog.log("update check: not run (no updater: not a bundled app with a feed)")
                return
            }
            guard c.updater.canCheckForUpdates else {
                AppLog.log("update check: not run (Sparkle cannot check now: a check or an update is already in progress)")
                return
            }
            AppLog.log("update check: asked by the user")
            c.checkForUpdates(nil)
        }
    }
}

final class UpdaterLog: NSObject, SPUUpdaterDelegate, SPUStandardUserDriverDelegate {
    let reminder: UpdateReminder
    private let appIsActive: () -> Bool

    init(reminder: UpdateReminder = .shared, appIsActive: @escaping () -> Bool = { NSApp.isActive }) {
        self.reminder = reminder
        self.appIsActive = appIsActive
    }

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        false
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        guard !handleShowingUpdate else { return }
        if appIsActive() { reminder.open() } else { reminder.remind(version: update.displayVersionString) }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { reminder.clear() }

    func standardUserDriverWillFinishUpdateSession() { reminder.clear() }

    private static func describe(_ e: Error) -> String {
        let n = e as NSError
        return "\(n.localizedDescription) (\(n.domain) \(n.code))"
    }

    private static func benign(_ e: Error) -> String? {
        let n = e as NSError
        guard n.domain == SUSparkleErrorDomain else { return nil }
        switch n.code {
        case Int(SUError.noUpdateError.rawValue): return "up to date"
        case Int(SUError.installationCanceledError.rawValue): return "install canceled by the user"
        default: return nil
        }
    }

    private static func kind(_ c: SPUUpdateCheck) -> String {
        switch c {
        case .updates: return "update check (user)"
        case .updatesInBackground: return "update check (background)"
        case .updateInformation: return "update check (information)"
        @unknown default: return "update check (kind \(c.rawValue))"
        }
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        AppLog.log("update check: found Beat Key \(item.displayVersionString) (build \(item.versionString))")
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: Error) {
        AppLog.log("update check: no update (\(UpdaterLog.describe(error)))")
    }

    func updater(_ updater: SPUUpdater, failedToDownloadUpdate item: SUAppcastItem, error: Error) {
        AppLog.shared.error("Updater", "update download of \(item.displayVersionString) failed: \(UpdaterLog.describe(error))")
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        AppLog.log("update: installing Beat Key \(item.displayVersionString)")
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        if let b = UpdaterLog.benign(error) { AppLog.log("update check: \(b)"); return }
        AppLog.shared.error("Updater", "update aborted: \(UpdaterLog.describe(error))")
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        let how = error.map { UpdaterLog.benign($0) ?? "stopped: \(UpdaterLog.describe($0))" } ?? "ok"
        AppLog.log("\(UpdaterLog.kind(updateCheck)) finished (\(how))")
    }
}

struct CheckForUpdatesButton: View {
    @ObservedObject var updater: AppUpdater
    var body: some View {
        Button(Brand.checkForUpdates) { updater.checkForUpdates() }
            .disabled(!updater.canCheck)
    }
}
