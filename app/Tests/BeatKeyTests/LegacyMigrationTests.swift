import XCTest
@testable import BeatKey

final class LegacyMigrationTests: XCTestCase {
    var root: URL!
    var logged: [String] = []
    var unloaded: [String] = []

    override func setUp() {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("beatkey-migration-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        logged = []
        unloaded = []
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func suite() -> (UserDefaults, String) {
        let n = "beatkey-migration-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: n)!
        addTeardownBlock { d.removePersistentDomain(forName: n) }
        return (d, n)
    }

    private func make() -> LegacyMigration {
        let (od, on) = suite()
        let (nd, nn) = suite()
        var oldAgent = LaunchAgentLoginItem(folder: root.appendingPathComponent("agents"), bundleID: LegacyName.bundleID)
        oldAgent.label = LegacyName.agentLabel
        let newAgent = LaunchAgentLoginItem(folder: root.appendingPathComponent("agents"), bundleID: "com.jshriver.beatkey")
        var m = LegacyMigration(oldDefaults: od, oldDomain: on, newDefaults: nd, newDomain: nn,
                                oldSupport: root.appendingPathComponent("old"),
                                newSupport: root.appendingPathComponent("new"),
                                oldAgent: oldAgent, newAgent: newAgent)
        m.oldPluginDomain = suite().1
        m.newPluginDomain = suite().1
        m.unloadOldAgent = { [unowned self] in unloaded.append($0) }
        m.log = { [unowned self] in logged.append($0) }
        return m
    }

    private func write(_ s: String, _ url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try s.write(to: url, atomically: true, encoding: .utf8)
    }

    func testNamesAreTheOldOnes() {
        XCTAssertEqual(LegacyName.bundleID, "com.jshriver." + "or" + "ion")
        XCTAssertEqual(LegacyName.agentLabel, LegacyName.bundleID + ".open-at-login")
    }

    func testDefaultsCopyEveryKeyWhenTheNewDomainIsEmpty() {
        let m = make()
        m.oldDefaults.set("amber", forKey: "accentName")
        m.oldDefaults.set(true, forKey: "helpMode")
        m.oldDefaults.set([1, 2, 3], forKey: "accentColor")
        m.copyDefaults()
        XCTAssertEqual(m.newDefaults.string(forKey: "accentName"), "amber")
        XCTAssertEqual(m.newDefaults.bool(forKey: "helpMode"), true)
        XCTAssertEqual(m.newDefaults.array(forKey: "accentColor") as? [Int], [1, 2, 3])
        XCTAssertTrue(logged.contains { $0.contains("copied 3 preference keys") })
    }

    func testPluginSuiteCopiesWhenTheNewOneIsEmpty() {
        let m = make()
        UserDefaults(suiteName: m.oldPluginDomain)!.set([160, 120, 255], forKey: "accentColor")
        m.copyDefaults()
        XCTAssertEqual(UserDefaults(suiteName: m.newPluginDomain)!.array(forKey: "accentColor") as? [Int], [160, 120, 255])
        XCTAssertTrue(logged.contains { $0.contains("copied 1 preference keys from \(m.oldPluginDomain)") })
        UserDefaults(suiteName: m.newPluginDomain)!.set([1, 2, 3], forKey: "accentColor")
        m.copyDefaults()
        XCTAssertEqual(UserDefaults(suiteName: m.newPluginDomain)!.array(forKey: "accentColor") as? [Int], [1, 2, 3])
    }

    func testPluginSuiteNamesAreTheOldAndNewOnes() {
        XCTAssertEqual(LegacyName.pluginSuite, "com.jshriver." + "or" + "ion.plugin")
        XCTAssertEqual(LegacyMigration.appDefault().newPluginDomain, "com.jshriver.beatkey.plugin")
    }

    func testDefaultsAreLeftAloneWhenTheNewDomainHasKeys() {
        let m = make()
        m.oldDefaults.set("old", forKey: "k")
        m.newDefaults.set("new", forKey: "other")
        m.copyDefaults()
        XCTAssertEqual(m.newDefaults.string(forKey: "other"), "new")
        XCTAssertNil(m.newDefaults.string(forKey: "k"))
    }

    func testDefaultsDoNothingWhenTheOldDomainIsEmpty() {
        let m = make()
        m.copyDefaults()
        XCTAssertTrue(logged.isEmpty)
    }

    func testFolderMergeMovesNewFilesAndNeverOverwrites() throws {
        let m = make()
        try write("old-cookies", m.oldSupport.appendingPathComponent("youtube-cookies.txt"))
        try write("old-tool", m.oldSupport.appendingPathComponent("bin/yt-dlp"))
        try write("old-deno", m.oldSupport.appendingPathComponent("bin/deno"))
        try write("keep-me", m.newSupport.appendingPathComponent("bin/yt-dlp"))
        m.mergeSupport()
        let fm = FileManager.default
        XCTAssertEqual(try String(contentsOf: m.newSupport.appendingPathComponent("youtube-cookies.txt")), "old-cookies")
        XCTAssertEqual(try String(contentsOf: m.newSupport.appendingPathComponent("bin/deno")), "old-deno")
        XCTAssertEqual(try String(contentsOf: m.newSupport.appendingPathComponent("bin/yt-dlp")), "keep-me")
        XCTAssertEqual(try String(contentsOf: m.oldSupport.appendingPathComponent("bin/yt-dlp")), "old-tool")
        XCTAssertFalse(fm.fileExists(atPath: m.oldSupport.appendingPathComponent("youtube-cookies.txt").path))
        XCTAssertTrue(logged.contains { $0.contains("3 moved") == false && $0.contains("2 moved, 1 left") })
    }

    func testAnotherAppsFolderUnderTheOldNameIsLeftAlone() throws {
        let m = make()
        let theirs = ["Defaults/favourites.plist", "profiles", "bin/helper", "bin/.config"]
        for f in theirs { try write("theirs", m.oldSupport.appendingPathComponent(f)) }
        try write("ours", m.oldSupport.appendingPathComponent("youtube-cookies.txt"))
        try write("ours", m.oldSupport.appendingPathComponent("bin/yt-dlp"))
        for _ in 0..<2 { m.mergeSupport() }
        for f in theirs {
            XCTAssertEqual(try? String(contentsOf: m.oldSupport.appendingPathComponent(f)), "theirs", f)
            XCTAssertFalse(FileManager.default.fileExists(atPath: m.newSupport.appendingPathComponent(f).path), f)
        }
        XCTAssertEqual(try? String(contentsOf: m.newSupport.appendingPathComponent("youtube-cookies.txt")), "ours")
        XCTAssertEqual(try? String(contentsOf: m.newSupport.appendingPathComponent("bin/yt-dlp")), "ours")
        XCTAssertTrue(logged.contains { $0.contains("not Beat Key's") }, logged.joined(separator: "\n"))
    }

    func testAFolderWithNothingOfOursIsNotTouched() throws {
        let m = make()
        try write("theirs", m.oldSupport.appendingPathComponent("Defaults/favourites.plist"))
        m.mergeSupport()
        XCTAssertFalse(FileManager.default.fileExists(atPath: m.newSupport.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: m.oldSupport.appendingPathComponent("Defaults/favourites.plist").path))
    }

    func testFolderMergeWithoutAnOldFolderDoesNothing() {
        let m = make()
        m.mergeSupport()
        XCTAssertFalse(FileManager.default.fileExists(atPath: m.newSupport.path))
        XCTAssertTrue(logged.isEmpty)
    }

    func testFolderMergeIsOneShot() throws {
        let m = make()
        try write("a", m.oldSupport.appendingPathComponent("youtube-cookies.txt"))
        m.mergeSupport()
        logged = []
        m.mergeSupport()
        XCTAssertTrue(logged.isEmpty)
        XCTAssertEqual(try String(contentsOf: m.newSupport.appendingPathComponent("youtube-cookies.txt")), "a")
    }

    func testLoginItemSwapKeepsOnAndRemovesTheOldAgent() throws {
        let m = make()
        try m.oldAgent.setEnabled(true)
        XCTAssertTrue(m.oldAgent.isEnabled)
        XCTAssertFalse(m.newAgent.isEnabled)
        m.swapLoginItem()
        XCTAssertTrue(m.newAgent.isEnabled)
        XCTAssertFalse(m.oldAgent.isEnabled)
        XCTAssertEqual(unloaded, [LegacyName.agentLabel])
        let data = try Data(contentsOf: m.newAgent.plist)
        let p = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        XCTAssertEqual(p?["Label"] as? String, "com.jshriver.beatkey.open-at-login")
        XCTAssertEqual(p?["ProgramArguments"] as? [String], ["/usr/bin/open", "-b", "com.jshriver.beatkey"])
    }

    func testLoginItemSwapKeepsOffWhenThereWasNoOldAgent() {
        let m = make()
        m.swapLoginItem()
        XCTAssertFalse(m.newAgent.isEnabled)
        XCTAssertTrue(unloaded.isEmpty)
    }
}
