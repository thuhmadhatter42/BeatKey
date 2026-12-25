import Foundation
import XCTest
@testable import BeatKey

final class LinkHistoryTests: XCTestCase {
    private var dir: URL!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("bk-links-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func defaults() -> UserDefaults { UserDefaults(suiteName: TestPrefs.name("links-"))! }

    private func result(_ name: String, link: String? = nil, bpm: String? = "140.0") -> Result {
        Result(file: dir.appendingPathComponent(name), name: name, bpm: bpm,
               keys: bpm == nil ? [] : [("Cm", 80)], link: link)
    }

    func testRecentKeepsTheLinkAcrossLaunchesAndRereading() {
        let d = defaults()
        let a = RecentStore(defaults: d)
        a.record(result("a.mp3", link: "https://youtu.be/a"))
        a.record(result("a.mp3"))
        let b = RecentStore(defaults: d)
        XCTAssertEqual(b.readings.map(\.link), ["https://youtu.be/a"])
        XCTAssertEqual(b.links.map(\.url), ["https://youtu.be/a"])
    }

    func testDownloadWithNoReadingStillKeepsItsLink() {
        let store = RecentStore(defaults: defaults())
        store.record(result("short.mp3", link: "https://youtu.be/s", bpm: nil))
        XCTAssertEqual(store.readings.map(\.link), ["https://youtu.be/s"])
    }

    func testLinkHistoryOutlivesTheThirtyRecentsAndClearEmptiesBoth() {
        let d = defaults()
        let store = RecentStore(defaults: d)
        store.record(result("first.mp3", link: "https://youtu.be/first"))
        for i in 0..<35 { store.record(result("f\(i).wav")) }
        XCTAssertFalse(store.readings.contains { $0.name == "first.mp3" })
        XCTAssertEqual(store.links.map(\.url), ["https://youtu.be/first"])
        store.clear()
        XCTAssertTrue(RecentStore(defaults: d).links.isEmpty)
    }

    func testRenameKeepsTheLink() {
        let store = RecentStore(defaults: defaults())
        store.record(result("a.mp3", link: "u"))
        store.moved(from: dir.appendingPathComponent("a.mp3").path, to: dir.appendingPathComponent("b.mp3"))
        XCTAssertEqual(store.readings.first?.link, "u")
    }

    func testOldRecentsLoadUnchanged() throws {
        let old = Data(#"[{"path":"/x/a.mp3","name":"a.mp3","bpm":"100.0","keys":[{"name":"Am","percent":80}],"date":700000000}]"#.utf8)
        let d = defaults()
        d.set(old, forKey: RecentStore.key)
        let store = RecentStore(defaults: d)
        XCTAssertEqual(store.readings.map(\.name), ["a.mp3"])
        XCTAssertNil(store.readings.first?.link)
        XCTAssertTrue(store.links.isEmpty)
        XCTAssertEqual(d.data(forKey: RecentStore.key), old)
        XCTAssertNil(d.data(forKey: RecentStore.unreadableKey))
    }

    func testOldLinkFilesAttachOnlyExactUnambiguousMatches() throws {
        let log = dir.appendingPathComponent("(26-11-9) DL LINKS.txt")
        LinksLog.append(url: "https://y/one", name: "one.mp3", to: log)
        LinksLog.append(url: "https://y/two-a", name: "two.mp3", to: log)
        LinksLog.append(url: "https://y/two-b", name: "two.mp3", to: log)
        LinksLog.append(url: "https://y/far", name: "far.mp3", to: log)
        LinksLog.append(url: "https://y/part", name: "one.mp3.bak", to: log)
        try Data("Input URL: https://y/other\nDownloaded: three.mp3\n\n".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        let store = RecentStore(defaults: defaults())
        for n in ["one.mp3", "two.mp3", "three.mp3"] { store.record(result(n)) }
        store.record(Result(file: URL(fileURLWithPath: "/elsewhere/far.mp3"), name: "far.mp3", bpm: "90.0", keys: []))
        XCTAssertTrue(store.needsLinks)
        store.attach(LinksLog.entries(in: dir), downloadedTo: dir)
        let byName = Dictionary(uniqueKeysWithValues: store.readings.map { ($0.name, $0.link) })
        XCTAssertEqual(byName["one.mp3"], "https://y/one")
        XCTAssertEqual(byName["two.mp3"], .some(nil))
        XCTAssertEqual(byName["three.mp3"], .some(nil))
        XCTAssertEqual(byName["far.mp3"], .some(nil))
        XCTAssertEqual(store.links.map(\.url), ["https://y/one"])
    }

    func testSaveWritesADatedFileAndNeverOverwrites() throws {
        let day = DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: 25).date!
        let links = [SavedLink(url: "u1", name: "a.mp3", date: day), SavedLink(url: "u2", name: "b.mp3", date: day)]
        let first = try LinksLog.save(links, to: dir, now: day)
        XCTAssertEqual(first.lastPathComponent, "(26-12-25) SAVED LINKS.txt")
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8),
                       LinksLog.line(url: "u1", name: "a.mp3") + LinksLog.line(url: "u2", name: "b.mp3"))
        try Data("mine".utf8).write(to: first)
        let second = try LinksLog.save(links, to: dir, now: day)
        XCTAssertEqual(second.lastPathComponent, "(26-12-25) SAVED LINKS 2.txt")
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "mine")
    }

    func testLinksFileSwitchIsOnByDefaultAndRemembered() {
        let d = defaults()
        XCTAssertTrue(LinksLogSettings.saved(defaults: d))
        LinksLogSettings(defaults: d).set(false)
        XCTAssertFalse(LinksLogSettings.saved(defaults: d))
        XCTAssertFalse(LinksLogSettings(defaults: d).writesFile)
    }

    func testRecentEntryWithALinkOffersShowCopyAndOpen() {
        let store = RecentStore(defaults: defaults())
        store.record(result("plain.wav"))
        store.record(result("dl.mp3", link: "https://youtu.be/abc"))
        var copied: [String] = [], opened: [String] = [], shown: [String] = []
        let items = RecentsMenu.entries(store, busy: true, show: { shown.append($0.name) },
                                        copy: { copied.append($0) }, open: { opened.append($0) })
        XCTAssertEqual(items.count, 2)
        let subs = items[0].submenu ?? []
        XCTAssertEqual(subs.map(\.title), ["Show Reading", "Copy Link", "Open Link", "", "https://youtu.be/abc"])
        XCTAssertEqual(subs.map(\.enabled), [false, true, true, true, false])
        subs[1].action?(); subs[2].action?()
        XCTAssertEqual(copied, ["https://youtu.be/abc"])
        XCTAssertEqual(opened, ["https://youtu.be/abc"])
        XCTAssertNil(items[1].submenu)
        XCTAssertFalse(items[1].enabled)
        items[1].action?()
        XCTAssertEqual(shown, ["plain.wav"])
        XCTAssertEqual(PopupMenu.menu(items).items[0].submenu?.items.map(\.isEnabled).first, false)
    }

    func testOpenLinkOnlyOpensWebAddresses() {
        XCTAssertEqual(RecentsMenu.webURL("https://youtu.be/a")?.absoluteString, "https://youtu.be/a")
        XCTAssertEqual(RecentsMenu.webURL("youtu.be/a")?.absoluteString, "https://youtu.be/a")
        XCTAssertNil(RecentsMenu.webURL("file:///etc/passwd"))
        XCTAssertNil(RecentsMenu.webURL(""))
    }
}
