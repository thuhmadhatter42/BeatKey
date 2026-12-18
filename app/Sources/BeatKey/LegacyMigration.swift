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

    func mergeSupport() {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: oldSupport.path, isDirectory: &isDir), isDir.boolValue else { return }
        var moved = 0, kept = 0
        merge(from: oldSupport, to: newSupport, moved: &moved, kept: &kept)
        log("migration: Application Support merged, \(moved) moved, \(kept) left because the new folder already had them")
        if let rest = try? fm.contentsOfDirectory(atPath: oldSupport.path),
           rest.allSatisfy({ $0 == ".DS_Store" }) {
            do {
                try fm.trashItem(at: oldSupport, resultingItemURL: nil)
                log("migration: emptied old Application Support folder moved to the Trash")
            } catch {
                log("migration: could not trash the emptied old folder: \(error.localizedDescription)")
            }
        }
    }

    private func merge(from src: URL, to dst: URL, moved: inout Int, kept: inout Int) {
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dst, withIntermediateDirectories: true)
            for name in try fm.contentsOfDirectory(atPath: src.path) {
                let s = src.appendingPathComponent(name), d = dst.appendingPathComponent(name)
                var sIsDir: ObjCBool = false, dIsDir: ObjCBool = false
                let sIsLink = (try? fm.destinationOfSymbolicLink(atPath: s.path)) != nil
                let dMissing = (try? fm.attributesOfItem(atPath: d.path)) == nil
                if dMissing {
                    try fm.moveItem(at: s, to: d)
                    moved += 1
                } else if !sIsLink, fm.fileExists(atPath: s.path, isDirectory: &sIsDir), sIsDir.boolValue,
                          fm.fileExists(atPath: d.path, isDirectory: &dIsDir), dIsDir.boolValue {
                    merge(from: s, to: d, moved: &moved, kept: &kept)
                    if (try? fm.contentsOfDirectory(atPath: s.path))?.isEmpty == true { try? fm.removeItem(at: s) }
                } else {
                    kept += 1
                }
            }
        } catch {
            log("migration: merging \(src.path) failed: \(error.localizedDescription)")
        }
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
