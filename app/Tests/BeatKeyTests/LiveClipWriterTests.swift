import XCTest
@testable import BeatKey

final class LiveClipWriterTests: XCTestCase {
    private let home = FileManager.default.temporaryDirectory.appendingPathComponent("bk-live-\(UUID().uuidString)", isDirectory: true)

    override func tearDown() { try? FileManager.default.removeItem(at: home) }

    private func app(title: String, focusRoll: Bool = true) -> FakeAX {
        let roll = FakeAX("AXGroup", title: title)
        roll.identifier = "ClipDetailView.MidiEditorSplitter.NoteEditorView.KeyTrackRackView"
        roll.frame = CGRect(x: 648, y: 894, width: 978, height: 88)
        let slot = FakeAX("AXGroup", title: "in track 1-MIDI, scene 1")
        slot.identifier = "SessionView.Track[0].Slot[0]"
        let app = FakeAX("AXApplication")
        app.wins = [FakeAX("AXWindow", [roll, slot])]
        app.focusedNode = focusRoll ? roll : slot
        app.hit = app.focusedNode
        return app
    }

    private func live10(edit items: [String]) -> FakeAX {
        let app = FakeAX("AXApplication")
        app.bar = FakeAX("AXMenuBar", [FakeAX("AXMenuBarItem", title: "Edit", [FakeAX("AXMenu", items.map { FakeAX("AXMenuItem", title: $0) })])])
        return app
    }

    func testLiveIsOnTheListOfWriters() {
        XCTAssertTrue(ClipWriters.all.contains { $0.daw == .ableton })
    }

    func testDropCountsOnlyInsideTheNoteEditor() {
        XCTAssertTrue(LiveClipWriter.shared.editorContains(CGPoint(x: 900, y: 930), in: app(title: "1.1")))
        XCTAssertFalse(LiveClipWriter.shared.editorContains(CGPoint(x: 900, y: 860), in: app(title: "1.1")))
        XCTAssertFalse(LiveClipWriter.shared.editorContains(CGPoint(x: 900, y: 930), in: app(title: "1.1", focusRoll: false)))
    }

    func testPasteIsTakenOnlyInTheNoteEditor() {
        XCTAssertTrue(LiveClipWriter.shared.editorHasFocus(in: app(title: "x")))
        XCTAssertFalse(LiveClipWriter.shared.editorHasFocus(in: app(title: "x", focusRoll: false)))
    }

    func testLive10SaysItsFocusInTheEditMenu() {
        XCTAssertTrue(LiveClipWriter.shared.editorHasFocus(in: live10(edit: ["Copy", "Deactivate/Activate Note(s)"])))
        XCTAssertFalse(LiveClipWriter.shared.editorHasFocus(in: live10(edit: ["Copy", "Deactivate/Activate Clip(s)"])))
    }

    func testTheClickedSpotIsReadFromTheEditor() {
        XCTAssertEqual(LiveRoll.place(in: app(title: "Untitled clip, in track 2-MIDI, scene 1, 18.2.3")), "18.2.3")
        XCTAssertEqual(LiveRoll.place(inTitle: "Verse 2.1 clip, in track 2-MIDI, 1"), "1")
        XCTAssertEqual(LiveRoll.place(inTitle: "Untitled clip, scene 1, 17.3.1+"), "17.3.1+")
        XCTAssertEqual(LiveRoll.place(inTitle: "Untitled clip, scene 1, 1.2 to 1.3.2, (Duration: 0.1.1)"), "1.2")
        XCTAssertEqual(LiveRoll.place(inTitle: "Untitled clip, scene 1, -1.2"), "-1.2")
        XCTAssertNil(LiveRoll.place(inTitle: "Untitled clip"))
        XCTAssertNil(LiveRoll.place(in: app(title: "1.1", focusRoll: false)))
    }

    func testLive10NeverClicksTheTopOfTheWindow() {
        let window = CGRect(x: 0, y: 25, width: 1600, height: 875)
        XCTAssertTrue(LiveRoll.couldHoldTheRoll(CGPoint(x: 800, y: 780), window: window))
        XCTAssertFalse(LiveRoll.couldHoldTheRoll(CGPoint(x: 800, y: 200), window: window))
        XCTAssertFalse(LiveRoll.couldHoldTheRoll(CGPoint(x: 800, y: 895), window: window))
    }

    func testLive10NeverTakesADropOnAPluginWindow() {
        let live = CGRect(x: 0, y: 25, width: 1600, height: 875), plugin = CGRect(x: 400, y: 300, width: 376, height: 624)
        XCTAssertEqual(LiveRoll.mainWindow(of: [plugin, live], under: CGPoint(x: 100, y: 800)), live)
        XCTAssertNil(LiveRoll.mainWindow(of: [plugin, live], under: CGPoint(x: 500, y: 800)))
    }

    private func serve(_ port: UInt16, _ reply: @escaping (OSC.Message) -> OSC.Message) throws -> Int32 {
        let fd = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        var a = UDP.loopback(port)
        XCTAssertEqual(withUnsafePointer(to: &a) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }, 0)
        Thread.detachNewThread {
            while true {
                var buf = [UInt8](repeating: 0, count: 2048), from = sockaddr_in(), len = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(fd, &buf, buf.count, 0, $0, &len) } }
                guard n > 0, let m = OSC.decode(Data(buf[0..<n])) else { return }
                let out = OSC.encode(reply(m))
                _ = out.withUnsafeBytes { o in withUnsafePointer(to: &from) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(fd, o.baseAddress, o.count, 0, $0, len) } } }
            }
        }
        return fd
    }

    private func pong(pid: Int32, version: String = LiveScript.version) -> OSC.Message {
        OSC.Message("/beatkey/pong", [.string(version), .int(1), .int(12), .int(pid)])
    }

    func testWithTwoLivesOpenTheChordGoesToTheOneAsked() throws {
        let one = try serve(47_061) { _ in self.pong(pid: 10) }
        var asked: OSC.Message?
        let two = try serve(47_062) { m in
            if m.address == "/beatkey/ping" { return self.pong(pid: 12) }
            asked = m
            return OSC.Message("/beatkey/added", [.float(4)])
        }
        defer { shutdown(one, SHUT_RDWR); close(one); shutdown(two, SHUT_RDWR); close(two) }
        let script = try LiveScript.of(pid: 12, ports: 47_061...47_063)
        XCTAssertEqual(script.port, 47_062)
        XCTAssertEqual(try script.put(ClipChord(notes: [61, 65, 68], bars: 2), at: "1.3", exactly: true), .added)
        XCTAssertEqual(asked, OSC.Message("/beatkey/chord", [.int(2), .int(Int32(ChordClip.velocity)), .int(1), .string("1.3"), .int(61), .int(65), .int(68)]))
        XCTAssertThrowsError(try LiveScript.of(pid: 99, ports: 47_061...47_063))
    }

    func testAnOlderScriptStillRunningAsksForOneRestart() throws {
        let fd = try serve(47_064) { _ in OSC.Message("/beatkey/pong", [.string("1"), .int(1), .int(12)]) }
        defer { shutdown(fd, SHUT_RDWR); close(fd) }
        XCTAssertThrowsError(try LiveScript.of(pid: 12, ports: 47_064...47_064)) { XCTAssertEqual("\($0)", LiveSetup.restart) }
    }

    func testLivesRefusalIsPassedOnInItsOwnWords() throws {
        let fd = try serve(47_065) { m in m.address == "/beatkey/ping" ? self.pong(pid: 12) : OSC.Message("/beatkey/error", [.string("The open clip is audio.")]) }
        defer { shutdown(fd, SHUT_RDWR); close(fd) }
        XCTAssertThrowsError(try LiveScript.of(pid: 12, ports: 47_065...47_065).put(ClipChord(notes: [60], bars: 1), at: nil, exactly: false)) {
            XCTAssertEqual("\($0)", "The open clip is audio.")
        }
    }

    func testASilentLiveIsToldToRestartOnlyIfItOpenedBeforeTheInstall() {
        let now = Date()
        XCTAssertEqual(LiveSetup.silent(liveOpened: now, installed: now + 60), LiveSetup.restart)
        XCTAssertEqual(LiveSetup.silent(liveOpened: now, installed: now - 60), LiveSetup.pick)
    }

    func testTheUserLibraryIsWhereLiveSaysItIs() throws {
        let moved = home.appendingPathComponent("Sets/My Library", isDirectory: true)
        let prefs = home.appendingPathComponent("Library/Preferences/Ableton/Live 12.4", isDirectory: true)
        for d in [moved, prefs] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
        try """
        <UserLibrary><LibraryProject Id="0"><ProjectName Value="My Library" /><DisplayName Value="x" />
        <ProjectPath Value="\(home.path)/Sets/" /></LibraryProject></UserLibrary>
        """.write(to: prefs.appendingPathComponent("Library.cfg"), atomically: true, encoding: .utf8)
        XCTAssertTrue(LiveSetup.libraries(home: home).map(\.standardizedFileURL.path).contains(moved.standardizedFileURL.path))
    }

    private func script() -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/BeatKey/Resources/BeatKeyAbleton.py")
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    func testTheScriptIsInstalledOnceAndRefreshedWhenOld() throws {
        let driver = AbletonDriver(userLibrary: home)
        XCTAssertTrue(LiveSetup.installIfNeeded(in: home, script: script()))
        XCTAssertFalse(LiveSetup.installIfNeeded(in: home, script: script()))
        try "VERSION = \"1\"".write(to: driver.installedScript, atomically: true, encoding: .utf8)
        XCTAssertTrue(LiveSetup.installIfNeeded(in: home, script: script()))
        XCTAssertTrue(try String(contentsOf: driver.installedScript, encoding: .utf8).contains("VERSION = \"\(LiveScript.version)\"\n"))
    }

    func testTheScriptWaitsForBeatKeysOwnMidiPortAndPorts() {
        let script = self.script()
        XCTAssertTrue(script.contains("MIDI_PORT = \"\(MidiOut.sourceName)\"\n"))
        XCTAssertTrue(script.contains("range(\(LiveScript.ports.lowerBound), \(LiveScript.ports.upperBound + 1))"))
    }

    func testNoPromptFoldersAreLeftAloneAtLaunch() {
        let me = URL(fileURLWithPath: "/Users/x", isDirectory: true)
        XCTAssertTrue(LiveSetup.isPrivate(URL(fileURLWithPath: "/Users/x/Documents/Ableton/User Library"), home: me))
        XCTAssertFalse(LiveSetup.isPrivate(URL(fileURLWithPath: "/Users/x/Music/Ableton/User Library"), home: me))
    }
}
