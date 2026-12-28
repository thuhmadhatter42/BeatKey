import Foundation

enum LegacyName {
    static let stem = "Or" + "ion"
    static let bundleID = "com.jshriver." + stem.lowercased()
    static let agentLabel = bundleID + ".open-at-login"
    static let pluginSuite = bundleID + ".plugin"
}

struct LegacyMigration {
    var oldDefaults: UserDefaults
    var oldDomain: String
    var newDefaults: UserDefaults
    var newDomain: String
    var oldSupport: URL
    var newSupport: URL
    var oldAgent: LaunchAgentLoginItem
    var newAgent: LaunchAgentLoginItem
    var oldPluginDomain = LegacyName.pluginSuite
    var newPluginDomain = House.bundleID + ".plugin"
    var unloadOldAgent: (String) -> Void = LegacyMigration.launchctlRemove
    var log: (String) -> Void = { AppLog.log($0) }

    static func appDefault() -> LegacyMigration {
        let fm = FileManager.default
        let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        var oldAgent = LaunchAgentLoginItem()
        oldAgent.label = LegacyName.agentLabel
        oldAgent.bundleID = LegacyName.bundleID
        return LegacyMigration(oldDefaults: .standard, oldDomain: LegacyName.bundleID,
                               newDefaults: .standard, newDomain: House.bundleID,
                               oldSupport: support.appendingPathComponent(LegacyName.stem, isDirectory: true),
                               newSupport: support.appendingPathComponent("Beat Key", isDirectory: true),
                               oldAgent: oldAgent, newAgent: LaunchAgentLoginItem())
    }

    static func runAtLaunch() {
        appDefault().run()
    }

    func run() {
        copyDefaults()
        mergeSupport()
        swapLoginItem()
    }

    func copyDefaults() {
        copyDomain(from: oldDomain, to: newDomain)
        copyDomain(from: oldPluginDomain, to: newPluginDomain)
    }

    private func copyDomain(from oldName: String, to newName: String) {
        guard let old = oldDefaults.persistentDomain(forName: oldName), !old.isEmpty else { return }
        let current = newDefaults.persistentDomain(forName: newName) ?? [:]
        guard current.isEmpty else {
            log("migration: preferences already under \(newName), nothing copied")
            return
        }
        guard let target = newName == newDomain ? newDefaults : UserDefaults(suiteName: newName) else { return }
        for (k, v) in old { target.set(v, forKey: k) }
        target.synchronize()
        log("migration: copied \(old.count) preference keys from \(oldName) to \(newName)")
    }

    static let ownFiles = DownloadTool.allCases.map { "bin/" + $0.fileName } + [".last-ytdlp-upgrade", CookieFile.fileName]

    func mergeSupport() {
        let fm = FileManager.default
        func present(_ u: URL) -> Bool { (try? fm.attributesOfItem(atPath: u.path)) != nil }
        guard present(oldSupport) else { return }
        var moved = 0, kept = 0
        for name in LegacyMigration.ownFiles where present(oldSupport.appendingPathComponent(name)) {
            let to = newSupport.appendingPathComponent(name)
            guard !present(to) else { kept += 1; continue }
            do {
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.moveItem(at: oldSupport.appendingPathComponent(name), to: to)
                moved += 1
            } catch {
                log("migration: moving \(name) failed: \(error.localizedDescription)")
            }
        }
        if moved + kept > 0 { log("migration: Application Support merged, \(moved) moved, \(kept) left because the new folder already had them") }
        for folder in [oldSupport.appendingPathComponent("bin"), oldSupport] { rmdir(folder.path) }
        func names(_ folder: String) -> [String] { (try? fm.contentsOfDirectory(atPath: oldSupport.appendingPathComponent(folder).path)) ?? [] }
        let found = names("").filter { $0 != "bin" } + names("bin").map { "bin/" + $0 }
        if found.contains(where: { !LegacyMigration.ownFiles.contains($0) && !$0.hasSuffix(".DS_Store") }) { log("migration: \(oldSupport.lastPathComponent) holds files that are not Beat Key's; left alone") }
    }

    func swapLoginItem() {
        guard oldAgent.isEnabled else { return }
        do {
            if !newAgent.isEnabled { try newAgent.setEnabled(true) }
            unloadOldAgent(oldAgent.label)
            try FileManager.default.trashItem(at: oldAgent.plist, resultingItemURL: nil)
            log("migration: Open at Login agent moved from \(oldAgent.label) to \(newAgent.label)")
        } catch {
            log("migration: Open at Login swap failed: \(error.localizedDescription)")
        }
    }

    static func launchctlRemove(_ label: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        p.arguments = ["remove", label]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        do { try p.run(); p.waitUntilExit() } catch {
            AppLog.log("migration: launchctl remove \(label) failed: \(error.localizedDescription)")
        }
    }
}
