import XCTest
@testable import BeatKey

/// A fake accessibility tree: enough of AXUIElement to drive the DAW routes.
final class FakeAX: AXNode {
    var role: String?
    var subrole: String?
    var title: String?
    var desc: String?
    var help: String?
    var identifier: String?
    var valueText: String?
    var settable = false
    var selected = false
    var focused = false
    var reportsFocus = true
    /// What the field shows after a set (a DAW that mangles "1|1|000" into "11000").
    var transform: ((String) -> String)?
    var frame: CGRect?
    weak var parentNode: FakeAX?
    var kids: [FakeAX] = []
    var wins: [FakeAX] = []
    var bar: FakeAX?
    /// The app's focused element (kAXFocusedUIElementAttribute), apps only.
    var focusedNode: FakeAX?
    var onPress: ((FakeAX) -> Void)?
    var hit: FakeAX?
    func element(at point: CGPoint) -> AXNode? { hit }
    var pressed = 0

    init(_ role: String, title: String? = nil, desc: String? = nil, help: String? = nil, value: String? = nil,
         settable: Bool = false, _ kids: [FakeAX] = []) {
        self.role = role; self.title = title; self.desc = desc; self.help = help; valueText = value
        self.settable = settable
        add(kids)
    }

    @discardableResult func add(_ k: [FakeAX]) -> FakeAX { for c in k { c.parentNode = self; kids.append(c) }; return self }

    var children: [AXNode] { kids + wins.filter { _ in role == "AXApplication" } }
    var parent: AXNode? { parentNode }
    var isValueSettable: Bool { settable }
    var windows: [AXNode] { wins }
    var focusedWindow: AXNode? { wins.last }
    var menuBar: AXNode? { bar }
    var focusedElement: AXNode? { focusedNode }
    var isFocused: Bool? { reportsFocus ? focused : nil }
    func setValue(_ text: String) -> Bool { guard settable else { return false }; valueText = transform?(text) ?? text; return true }
    func setBool(_ attribute: String, _ on: Bool) -> Bool {
        switch attribute {
        case kAXSelectedAttribute: selected = on; return role == "AXRow"
        case kAXFocusedAttribute: focused = on; return true
        default: return true
        }
    }
    @discardableResult func perform(_ action: String) -> Bool {
        guard action == kAXPressAction || action == kAXShowMenuAction || action == kAXRaiseAction else { return false }
        if action == kAXRaiseAction { return true }
        pressed += 1
        onPress?(self)
        return onPress != nil || ["AXButton", "AXMenuItem", "AXRadioButton", "AXCheckBox", "AXPopUpButton"].contains(role ?? "")
    }

    /// Depth-first search by any visible text (tests only).
    func find(_ text: String) -> FakeAX? {
        if [title, desc, valueText].contains(where: { $0 == text }) { return self }
        for k in kids + wins { if let f = k.find(text) { return f } }
        return nil
    }
}

final class TypedKeysTests: XCTestCase {
    func testTypingIgnoresAHeldModifier() {
        let events = CGKeys.typing("140.5")
        XCTAssertEqual(events.count, 10)
        XCTAssertTrue(events.allSatisfy { $0.flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift]).isEmpty })
    }
}

final class FakeKeys: AXKeys {
    var typed: [String] = []
    var keys: [CGKeyCode] = []
    var clicks: [CGPoint] = []
    var onType: ((String) -> Void)?
    var onDoubleClick: (() -> Void)?
    func type(_ text: String, pid: pid_t) { typed.append(text); onType?(text) }
    func key(_ code: CGKeyCode, flags: CGEventFlags, pid: pid_t) { keys.append(code) }
    func doubleClick(_ at: CGPoint) { clicks.append(at); onDoubleClick?() }
}

final class AXDriverTests: XCTestCase {
    private func runner(_ app: FakeAX, _ keys: FakeKeys) -> () -> AXRunner {
        { AXRunner(app: app, pid: 1, keys: keys, timeout: 0.05, poll: 0.01, doubleClick: 0) }
    }

    private func menuBar(_ menus: [(String, [FakeAX])]) -> FakeAX {
        FakeAX("AXMenuBar", menus.map { FakeAX("AXMenuBarItem", title: $0.0, [FakeAX("AXMenu", $0.1)]) })
    }

    // MARK: matching

    func testNormFoldsEllipsisAccidentalsColonsAndCase() {
        XCTAssertEqual(AXText.norm("Add Key Change…"), "add key change")
        XCTAssertEqual(AXText.norm("Add Key Change..."), "add key change")
        XCTAssertEqual(AXText.norm("  BPM: "), "bpm")
        XCTAssertEqual(AXText.norm("E♭  minor"), "eb minor")
        XCTAssertEqual(AXText.norm("F♯ major"), "f# major")
    }

    func testMatchUsesRoleLabelAndHelp() {
        let b = FakeAX("AXButton", title: "OK")
        XCTAssertTrue(AXMatch(roles: ["AXButton"], labels: ["ok"]).hit(b))
        XCTAssertFalse(AXMatch(roles: ["AXTextField"], labels: ["OK"]).hit(b))
        let t = FakeAX("AXSlider", help: "Indicates the playback or recording speed. Drag vertically…")
        XCTAssertTrue(AXMatch().helped("indicates the playback or recording speed").hit(t))
        XCTAssertFalse(AXMatch(labels: ["Tempo"]).hit(t))
    }

    func testMenuPathAcceptsEitherEllipsis() {
        let app = FakeAX("AXApplication")
        app.bar = menuBar([("File", [FakeAX("AXMenuItem", title: "Save")]),
                           ("Event", [FakeAX("AXMenuItem", title: "Tempo Operations"), FakeAX("AXMenuItem", title: "Add Key Change...")])])
        XCTAssertEqual(AXFind.menuItem([["Event"], ["Add Key Change…"]], in: app)?.title, "Add Key Change...")
        XCTAssertNil(AXFind.menuItem([["Event"], ["Add Meter Change…"]], in: app))
        XCTAssertNil(AXFind.menuItem([["Edit"], ["Add Key Change…"]], in: app))
    }

    func testFieldFoundByNeighbouringLabel() {
        let loc = FakeAX("AXTextField", value: "2|1|000")
        let bpm = FakeAX("AXTextField", value: "120.0000")
        let w = FakeAX("AXWindow", title: "Tempo Change", [
            FakeAX("AXCheckBox", title: "Snap To Bar", value: "1"),
            FakeAX("AXGroup", [FakeAX("AXStaticText", value: "Location:"), loc]),
            FakeAX("AXGroup", [FakeAX("AXStaticText", value: "BPM:"), FakeAX("AXGroup", [bpm])]),
        ])
        XCTAssertTrue(AXFind.field(["Location"], in: w) === loc)
        XCTAssertTrue(AXFind.field(["BPM"], in: w) === bpm)
        XCTAssertNil(AXFind.field(["Resolution"], in: w))
        let own = FakeAX("AXTextField", desc: "Tempo")
        XCTAssertTrue(AXFind.field(["Tempo"], in: FakeAX("AXGroup", [own])) === own)
    }

    func testKeyNamesSpellLikeDAWLists() {
        XCTAssertEqual(KeyNames.names(3, minor: true).prefix(2), ["Eb minor", "D# minor"])
        XCTAssertEqual(KeyNames.names(1, minor: false).first, "Db major")
        XCTAssertEqual(KeyNames.names(8, minor: true).first, "G# minor")
        XCTAssertEqual(KeyNames.names(6, minor: false).prefix(2), ["F# major", "Gb major"])
        XCTAssertEqual(AXPlans.bpmText(140.0), "140")
        XCTAssertEqual(AXPlans.bpmText(140.82), "140.82")
    }

    // MARK: Pro Tools

    private func proTools(addTempoButton: Bool = true, okInKeyDialog: Bool = true, pitchedOn: Bool = false,
                          pitchedSticks: Bool = false, at insertion: String = "    1| 1| 000",
                          keys: FakeKeys = FakeKeys()) -> PTFake {
        PTFake(addTempoButton: addTempoButton, okInKeyDialog: okInKeyDialog, pitchedOn: pitchedOn,
               pitchedSticks: pitchedSticks, insertion: insertion, keys: keys)
    }

    func testProToolsTempoAndKeyGoThroughTheirDialogs() {
        let pt = proTools()
        let r = AXSend.run(AXPlans.plan(.proTools, bpm: 140.82, tonic: (3, true)), runner: runner(pt.app, pt.keys))
        XCTAssertTrue(r.tempoSet, r.log.joined(separator: "\n"))
        XCTAssertTrue(r.keySet, r.log.joined(separator: "\n"))
        XCTAssertEqual(pt.committedTempo, "140.82")
        XCTAssertEqual(pt.committedKey, "Eb minor")
        XCTAssertEqual(pt.app.wins.count, 1, "both dialogs closed")
        XCTAssertFalse(pt.keys.keys.contains(KeyCode.escape), "no Escape needed")
    }

    func testProToolsKeyPickIsReadBackFromTheList() {
        let pt = proTools()
        pt.keyPressIgnored = true
        let r = AXSend.run(AXPlans.plan(.proTools, bpm: nil, tonic: (3, false)), runner: runner(pt.app, pt.keys))
        XCTAssertFalse(r.keySet)
        XCTAssertTrue(r.keyError?.contains("did not show as chosen") ?? false, r.keyError ?? "nil")
        XCTAssertNil(pt.committedKey, "OK never pressed: the dialog was cancelled")
        XCTAssertEqual(pt.app.wins.count, 1)
    }

    func testProToolsKeyAtAnotherBarIsRefused() {
        let pt = proTools(at: "    5| 1| 000")
        let r = AXSend.run(AXPlans.plan(.proTools, bpm: 92, tonic: (0, false)), runner: runner(pt.app, pt.keys))
        XCTAssertFalse(r.tempoSet); XCTAssertFalse(r.keySet)
        XCTAssertTrue(r.tempoError?.contains("tlcS") ?? false, r.tempoError ?? "nil")
        XCTAssertTrue(r.keyError?.contains("strt") ?? false, r.keyError ?? "nil")
        XCTAssertNil(pt.committedTempo); XCTAssertNil(pt.committedKey)
        XCTAssertTrue(pt.keys.typed.isEmpty, "nothing typed into a dialog that points at bar 5")
    }

    func testProToolsKeyFailsWhenEditPitchedTracksStaysOn() {
        let pt = proTools(pitchedOn: true, pitchedSticks: true)
        let r = AXSend.run(AXPlans.plan(.proTools, bpm: nil, tonic: (3, true)), runner: runner(pt.app, pt.keys))
        XCTAssertFalse(r.keySet, r.log.joined(separator: "\n"))
        XCTAssertTrue(r.keyError?.contains("Edit Pitched Tracks") ?? false, r.keyError ?? "nil")
    }

    func testProToolsMajorKeyStaysInMajorList() {
        let pt = proTools(pitchedOn: true)
        let r = AXSend.run(AXPlans.plan(.proTools, bpm: nil, tonic: (1, false)), runner: runner(pt.app, pt.keys))
        XCTAssertTrue(r.keySet)
        XCTAssertFalse(r.tempoSet)
        XCTAssertNil(r.tempoError, "no tempo asked")
        XCTAssertEqual(pt.committedKey, "Db major")
        XCTAssertEqual(pt.pitched, "0")
    }

    func testProToolsTempoNeedsTheTempoRulerButton() {
        let pt = proTools(addTempoButton: false)
        let r = AXSend.run(AXPlans.plan(.proTools, bpm: 92, tonic: nil), runner: runner(pt.app, pt.keys))
        XCTAssertFalse(r.tempoSet)
        XCTAssertTrue(r.tempoError?.contains("Add Tempo Change") ?? false, r.tempoError ?? "nil")
    }

    func testStuckDialogIsEscapedAndReported() {
        let pt = proTools(okInKeyDialog: false)
        let r = AXSend.run(AXPlans.plan(.proTools, bpm: nil, tonic: (0, false)), runner: runner(pt.app, pt.keys))
        XCTAssertFalse(r.keySet)
        XCTAssertTrue(r.keyError?.contains("OK") ?? false, r.keyError ?? "")
        XCTAssertTrue(r.log.contains { $0.hasPrefix("pressed Cancel") }, r.log.joined(separator: "\n"))
        XCTAssertEqual(pt.app.wins.count, 1, "the half-filled Key Change dialog is cancelled")
        XCTAssertNil(pt.committedKey)
    }

    func testNothingToFindFailsInsideTheTimeout() {
        let app = FakeAX("AXApplication"); app.wins = [FakeAX("AXWindow", title: "Edit")]
        let t0 = Date()
        let r = AXSend.run(AXPlans.plan(.proTools, bpm: 100, tonic: (0, false)), runner: runner(app, FakeKeys()))
        XCTAssertFalse(r.tempoSet); XCTAssertFalse(r.keySet)
        XCTAssertNotNil(r.tempoError); XCTAssertNotNil(r.keyError)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 2)
    }

    func testReadKeyTakesTheSelectedRowAndTheMinorSwitch() throws {
        let pt = proTools()
        pt.shownKey = ("Bb", true)
        let k = try ProToolsSend.readKey(pt.app, pid: 1, keys: pt.keys, timeout: 0.05)
        XCTAssertEqual(k, ProToolsKey(pc: 10, minor: true, name: "Bb minor"))
        XCTAssertEqual(pt.app.wins.count, 1, "the read-back dialog is cancelled")
        XCTAssertNil(pt.committedKey, "reading never presses OK")
    }

    func testPressesAreSpacedPastTheDoubleClickTime() {
        let pt = proTools()
        var stamps: [Date] = []
        pt.onKeyPress = { stamps.append(Date()) }
        let x = AXRunner(app: pt.app, pid: 1, keys: pt.keys, timeout: 0.05, poll: 0.01, doubleClick: 0.15)
        XCTAssertNoThrow(try x.run([.menu(ProToolsIDs.addKeyChange), .window(["Key Change"]), .choose(["Eb major"])]))
        XCTAssertEqual(stamps.count, 2, "menu press then the key press")
        XCTAssertGreaterThanOrEqual(stamps[1].timeIntervalSince(stamps[0]), 0.15,
                                    "Pro Tools reads two presses inside the double-click time as a double-click, which commits the dialog")
    }

    // MARK: Logic Pro

    private func logic(tempoSettable: Bool) -> (FakeAX, tempo: FakeAX, keyMenu: FakeAX, start: FakeAX) {
        let app = FakeAX("AXApplication", title: "Logic Pro")
        let tempo = FakeAX("AXSlider", desc: "Tempo", help: "Indicates the playback or recording speed. Drag vertically to speed up or slow down the tempo, or double-click and enter a new value.", value: "120", settable: tempoSettable)
        tempo.frame = CGRect(x: 600, y: 40, width: 60, height: 20)
        let menu = FakeAX("AXMenu", [FakeAX("AXMenuItem", title: "C major"), FakeAX("AXMenuItem", title: "E♭ minor"), FakeAX("AXMenuItem", title: "A minor")])
        let key = FakeAX("AXPopUpButton", help: "Indicates the key signature of the project. Choose a major or minor key signature from the pop-up menu.", value: "Cmaj")
        key.onPress = { k in if !k.kids.contains(where: { $0 === menu }) { k.add([menu]) } }
        let start = FakeAX("AXButton", desc: "Go to Beginning")
        app.wins = [FakeAX("AXWindow", title: "Untitled - Tracks", [FakeAX("AXGroup", desc: "Control Bar", [start, FakeAX("AXGroup", desc: "LCD", [tempo, key])])])]
        return (app, tempo, menu, start)
    }

    func testLogicSetsTheLCDTempoAndPicksTheKeyFromItsPopUp() {
        let (app, tempo, menu, start) = logic(tempoSettable: true)
        let keys = FakeKeys()
        logicEditor(app, tempo, keys, inPlace: true)
        let r = AXSend.run(AXPlans.plan(.logic, bpm: 128, tonic: (3, true)), runner: runner(app, keys))
        XCTAssertTrue(r.tempoSet); XCTAssertTrue(r.keySet, r.log.joined(separator: "\n"))
        XCTAssertEqual(tempo.valueText, "128")
        XCTAssertEqual(start.pressed, 1, "playhead to the project start first")
        XCTAssertEqual(menu.kids[1].pressed, 1, "E♭ minor picked")
        XCTAssertEqual(keys.clicks, [CGPoint(x: 630, y: 50)])
        XCTAssertEqual(keys.typed, ["128"])
    }

    private func logicEditor(_ app: FakeAX, _ tempo: FakeAX, _ keys: FakeKeys, opens: Bool = true, takes: Bool = true, inPlace: Bool = false) {
        let editor = inPlace ? tempo : FakeAX("AXTextField", value: tempo.valueText)
        editor.focused = true
        keys.onDoubleClick = { if opens { app.focusedNode = editor } }
        keys.onType = { t in if takes { editor.valueText = t; tempo.valueText = t } }
    }

    func testLogicTempoFallsBackToDoubleClickAndTyping() {
        let (app, tempo, _, _) = logic(tempoSettable: false)
        let keys = FakeKeys()
        logicEditor(app, tempo, keys)
        let r = AXSend.run(AXPlans.plan(.logic, bpm: 97.5, tonic: nil), runner: runner(app, keys))
        XCTAssertTrue(r.tempoSet, r.log.joined(separator: "\n"))
        XCTAssertEqual(keys.clicks, [CGPoint(x: 630, y: 50)], "the element's own centre")
        XCTAssertEqual(keys.typed, ["97.50"])
        XCTAssertEqual(keys.keys.last, KeyCode.return)
        XCTAssertTrue(r.log.contains { $0.contains("read back") && $0.contains("97.50") }, r.log.joined(separator: "\n"))
    }

    /// The edit-mode check (app-release Someday "Logic typeInto has no edit-mode check"): the double-click must
    /// open the display for typing (a text field takes focus) or nothing is typed and the send fails, logged.
    func testLogicTempoIsNeverTypedBlindWhenTheDisplayDidNotOpen() {
        var lines: [String] = []
        AppLog.sink = { lines.append($0) }
        defer { AppLog.sink = nil }
        let (app, tempo, _, _) = logic(tempoSettable: false)
        let keys = FakeKeys()
        logicEditor(app, tempo, keys, opens: false)
        let r = AXSend.run(AXPlans.plan(.logic, bpm: 97.5, tonic: nil), runner: runner(app, keys))
        XCTAssertFalse(r.tempoSet)
        XCTAssertEqual(keys.clicks.count, 1)
        XCTAssertTrue(keys.typed.isEmpty, "nothing typed into whatever had focus")
        XCTAssertFalse(keys.keys.contains(KeyCode.return))
        XCTAssertTrue(r.tempoError?.contains("did not open for typing") ?? false, r.tempoError ?? "nil")
        XCTAssertTrue(lines.contains { $0.contains("daw send:") && $0.contains("did not open for typing") }, lines.joined(separator: "\n"))
        XCTAssertThrowsError(try AXDAWDriver.report(.logic, SendPayload(bpm: 97.5, key: nil), r),
                             "a tempo that was not set is a failed send") { e in
            XCTAssertTrue("\(e)".contains("did not open for typing"), "the cap says why: \(e)")
        }
    }

    /// Typed, but the display still shows the old tempo: a failed send, never "set".
    func testLogicTypedTempoIsReadBack() {
        let (app, tempo, _, _) = logic(tempoSettable: false)
        let keys = FakeKeys()
        logicEditor(app, tempo, keys, takes: false)
        let r = AXSend.run(AXPlans.plan(.logic, bpm: 97.5, tonic: nil), runner: runner(app, keys))
        XCTAssertFalse(r.tempoSet)
        XCTAssertTrue(r.tempoError?.contains("reads 120") ?? false, r.tempoError ?? "nil")
    }

    func testLogicMissingKeyInMenuEscapesTheMenu() {
        let (app, _, _, _) = logic(tempoSettable: true)
        let keys = FakeKeys()
        let r = AXSend.run(AXPlans.plan(.logic, bpm: nil, tonic: (6, false)), runner: runner(app, keys))
        XCTAssertFalse(r.keySet)
        XCTAssertTrue(keys.keys.contains(KeyCode.escape))
    }

    // MARK: Studio One

    func testStudioOneTransportTempoAndKey() {
        let app = FakeAX("AXApplication", title: "Studio One")
        let tempo = FakeAX("AXTextField", title: "Tempo", value: "120.00", settable: true)
        let key = FakeAX("AXPopUpButton", title: "Key", value: "C")
        key.add([FakeAX("AXMenu", [FakeAX("AXMenuItem", title: "G major"), FakeAX("AXMenuItem", title: "Bb minor")])])
        app.wins = [FakeAX("AXWindow", title: "Song", [FakeAX("AXGroup", desc: "Transport", [tempo, key])])]
        let r = AXSend.run(AXPlans.plan(.studioOne, bpm: 150, tonic: (10, true)), runner: runner(app, FakeKeys()))
        XCTAssertTrue(r.tempoSet); XCTAssertTrue(r.keySet)
        XCTAssertEqual(tempo.valueText, "150")
        XCTAssertEqual((key.kids[0].kids[1]).pressed, 1)
    }

    func testStudioOneSongSetupIsTheSecondTempoRoute() {
        let app = FakeAX("AXApplication", title: "Studio Pro")
        app.wins = [FakeAX("AXWindow", title: "Song")]
        let field = FakeAX("AXTextField", value: "120", settable: true)
        let setup = FakeAX("AXMenuItem", title: "Song Setup...")
        setup.onPress = { _ in
            let w = FakeAX("AXWindow", title: "Song Setup")
            w.add([FakeAX("AXStaticText", value: "Tempo"), field, FakeAX("AXButton", title: "OK").also { b in b.onPress = { _ in app.wins.removeAll { $0 === w } } }])
            app.wins.append(w)
        }
        app.bar = menuBar([("Song", [setup])])
        let r = AXSend.run(AXPlans.plan(.studioOne, bpm: 88, tonic: nil), runner: runner(app, FakeKeys()))
        XCTAssertTrue(r.tempoSet, r.log.joined(separator: "\n"))
        XCTAssertEqual(field.valueText, "88")
    }

    // MARK: report

    func testReportAllSet() throws {
        let p = SendPayload(bpm: 140.82, key: "Ebm")
        let s = try AXDAWDriver.report(.logic, p, AXResult(tempoSet: true, keySet: true))
        XCTAssertEqual(s, "Set in Logic Pro: tempo 140.82, key Eb minor.")
    }

    func testReportPartialSaysWhatMissedAndWritesNoMidi() throws {
        let p = SendPayload(bpm: 120, key: "C")
        let s = try AXDAWDriver.report(.logic, p, AXResult(tempoSet: true, keySet: false, keyError: "no pop-up \"Key Signature\""))
        XCTAssertEqual(s, "Set in Logic Pro: tempo 120.00. Could not set key (no pop-up \"Key Signature\").")
        XCTAssertFalse(s.contains(".mid"))
    }

    func testReportNothingSetThrowsOneLine() {
        XCTAssertThrowsError(try AXDAWDriver.report(.logic, SendPayload(bpm: 140, key: nil), AXResult(tempoError: "no display"))) { e in
            XCTAssertEqual("\(e)", "Could not set tempo (no display).")
        }
    }

    // MARK: no BPM, field safety, cancel (J's 2026-11-05 17:20 report)

    func testNoBPMPayloadNeverTouchesTempo() throws {
        let r = Result(file: URL(fileURLWithPath: "/x"), name: "LIVE", bpm: nil, keys: [("D", 85)])
        let p = SendPayload(r)
        XCTAssertNil(p.bpm)
        XCTAssertEqual(DAWSendController.plan(p), "key only (no BPM yet)")
        XCTAssertNil(DAWSendController.plan(SendPayload(bpm: nil, key: nil)), "no BPM and no key: nothing sent")
        XCTAssertTrue(AXPlans.plan(.proTools, bpm: nil, tonic: p.tonic).tempo.isEmpty)
        let pt = proTools()
        let x = AXSend.run(AXPlans.plan(.proTools, bpm: nil, tonic: p.tonic), runner: runner(pt.app, pt.keys))
        XCTAssertTrue(x.keySet); XCTAssertFalse(pt.tempoOpened, "the Tempo Change dialog never opened")
        let s = try ProToolsSend.verdict(p, tempo: nil, key: .read("D major"))
        XCTAssertEqual(s, "Set in Pro Tools and read back: key D major. No BPM yet; tempo left alone.")
    }

    private func tempoDialog(locationField: FakeAX?, bpm: FakeAX, cancelCloses: Bool = true) -> FakeAX {
        let app = FakeAX("AXApplication", title: "Pro Tools")
        let edit = FakeAX("AXWindow", title: "Edit: Session")
        app.wins = [edit]
        locationField?.identifier = ProToolsIDs.tempoLocation
        bpm.identifier = ProToolsIDs.tempoBPM
        edit.add([FakeAX("AXButton", desc: "Add Tempo Change").also { b in
            b.onPress = { _ in
                let w = FakeAX("AXWindow", title: "Tempo Change")
                w.add([FakeAX("AXStaticText", value: "Location:")])
                w.add([locationField ?? FakeAX("AXStaticText", value: "3| 1| 000")])
                w.add([FakeAX("AXStaticText", value: "BPM:"), bpm,
                       FakeAX("AXButton", title: "Cancel").also { c in if cancelCloses { c.onPress = { _ in app.wins.removeAll { $0 === w } } } },
                       FakeAX("AXButton", title: "OK").also { o in o.onPress = { _ in app.wins.removeAll { $0 === w } } }])
                app.wins.append(w)
            }
        }])
        return app
    }

    func testLocationLabelNeverFallsThroughToTheBPMField() {
        let bpm = FakeAX("AXTextField", value: "120.0000", settable: true)
        let w = FakeAX("AXWindow", title: "Tempo Change", [FakeAX("AXStaticText", value: "Location:"), FakeAX("AXStaticText", value: "3| 1| 000"),
                                                           FakeAX("AXStaticText", value: "BPM:"), bpm])
        XCTAssertNil(AXFind.field(["Location"], in: w, accept: AXFieldKind.time.accepts))
        XCTAssertNil(AXFind.field(["Location"], in: w), "never walks past the BPM: label")
        XCTAssertTrue(AXFind.field(["BPM"], in: w, accept: AXFieldKind.tempo(88).accepts) === bpm)
        let bad = FakeAX("AXWindow", [FakeAX("AXStaticText", value: "Location:"), FakeAX("AXTextField", value: "120.0000")])
        XCTAssertNil(AXFind.field(["Location"], in: bad, accept: AXFieldKind.time.accepts))
        XCTAssertNotNil(AXFind.field(["Location"], in: bad))
    }

    func testMissingLocationCancelsTheDialogAndLeavesBPMAlone() {
        let bpm = FakeAX("AXTextField", value: "120.0000", settable: true)
        let app = tempoDialog(locationField: nil, bpm: bpm)
        let keys = FakeKeys()
        let r = AXSend.run(AXPlans.plan(.proTools, bpm: 88.12, tonic: nil), runner: runner(app, keys))
        XCTAssertFalse(r.tempoSet)
        XCTAssertEqual(bpm.valueText, "120.0000", "BPM untouched")
        XCTAssertEqual(app.wins.count, 1, "Tempo Change cancelled")
        XCTAssertTrue(r.log.contains { $0.hasPrefix("pressed Cancel") }, r.log.joined(separator: "\n"))
        XCTAssertTrue(keys.typed.isEmpty, "nothing typed anywhere")
        XCTAssertTrue(r.tempoError?.contains("no field \"tlcS\"") ?? false, r.tempoError ?? "")
    }

    func testMangledLocationReadBackAborts() {
        let loc = FakeAX("AXTextField", value: "3|1|000", settable: true)
        loc.transform = { $0.filter(\.isNumber) }     // "1|1|000" -> "11000"
        let bpm = FakeAX("AXTextField", value: "120.0000", settable: true)
        let app = tempoDialog(locationField: loc, bpm: bpm)
        let r = AXSend.run(AXPlans.plan(.proTools, bpm: 88, tonic: nil), runner: runner(app, FakeKeys()))
        XCTAssertFalse(r.tempoSet)
        XCTAssertEqual(bpm.valueText, "120.0000")
        XCTAssertEqual(app.wins.count, 1)
    }

    func testBPMReadBackMustMatchAndBeInRange() {
        XCTAssertNil(AXFieldKind.tempo(88.12).refusal("88.1200", typed: "88.12"))
        XCTAssertNotNil(AXFieldKind.tempo(88.12).refusal("8812", typed: "88.12"))
        XCTAssertNotNil(AXFieldKind.tempo(88.12).refusal("88.2", typed: "88.12"))
        XCTAssertNotNil(AXFieldKind.tempo(88.12).refusal(nil, typed: "88.12"))
        XCTAssertNotNil(AXFieldKind.tempo(1100).refusal("1100", typed: "1100"))
        XCTAssertNil(AXFieldKind.time.refusal("1| 1| 000", typed: "1|1|000"))
        XCTAssertNotNil(AXFieldKind.time.refusal("11000", typed: "1|1|000"))
        let bpm = FakeAX("AXTextField", value: "120.0000", settable: true)
        bpm.transform = { $0.filter(\.isNumber) }
        let app = tempoDialog(locationField: FakeAX("AXTextField", value: "    1| 1| 000"), bpm: bpm)
        let r = AXSend.run(AXPlans.plan(.proTools, bpm: 88.12, tonic: nil), runner: runner(app, FakeKeys()))
        XCTAssertFalse(r.tempoSet)
        XCTAssertEqual(app.wins.count, 1)
        XCTAssertTrue(r.tempoError?.contains("8812") ?? false, r.tempoError ?? "")
        let bpm2 = FakeAX("AXTextField", value: "120.0000", settable: true)
        let app2 = tempoDialog(locationField: FakeAX("AXTextField", value: "    1| 1| 000"), bpm: bpm2)
        let r2 = AXSend.run(AXPlans.plan(.proTools, bpm: 1100, tonic: nil), runner: runner(app2, FakeKeys()))
        XCTAssertFalse(r2.tempoSet); XCTAssertEqual(bpm2.valueText, "120.0000"); XCTAssertEqual(app2.wins.count, 1)
    }

    func testFieldThatDoesNotReportFocusGetsNoKeystrokes() {
        let bpm = FakeAX("AXTextField", value: "120.0000")
        bpm.reportsFocus = false
        let app = tempoDialog(locationField: FakeAX("AXTextField", value: "    1| 1| 000"), bpm: bpm)
        let keys = FakeKeys()
        let r = AXSend.run(AXPlans.plan(.proTools, bpm: 90, tonic: nil), runner: runner(app, keys))
        XCTAssertFalse(r.tempoSet)
        XCTAssertTrue(keys.typed.isEmpty); XCTAssertFalse(keys.keys.contains(KeyCode.a))
        XCTAssertEqual(app.wins.count, 1)
    }

    func testDialogLeftOpenFromBeforeRunsNothing() {
        let pt = proTools()
        pt.app.wins.append(FakeAX("AXWindow", title: "Tempo Change", [FakeAX("AXButton", title: "OK")]))
        let r = AXSend.run(AXPlans.plan(.proTools, bpm: 90, tonic: (0, false)), runner: runner(pt.app, pt.keys))
        XCTAssertFalse(r.tempoSet); XCTAssertFalse(r.keySet)
        XCTAssertTrue(r.tempoError?.contains("already open") ?? false, r.tempoError ?? "")
        XCTAssertFalse(pt.tempoOpened); XCTAssertTrue(pt.keys.keys.isEmpty); XCTAssertTrue(pt.keys.typed.isEmpty)
    }

    func testStuckDialogStopsTheKeyJob() {
        let bpm = FakeAX("AXTextField", value: "120.0000", settable: true)
        let app = tempoDialog(locationField: nil, bpm: bpm, cancelCloses: false)
        let keys = FakeKeys()
        let r = AXSend.run(AXPlans.plan(.proTools, bpm: 90, tonic: (0, false)), runner: runner(app, keys))
        XCTAssertFalse(r.tempoSet); XCTAssertFalse(r.keySet)
        XCTAssertEqual(keys.keys, [KeyCode.escape], "Cancel did not close it: one Escape, then stop")
        XCTAssertTrue(r.keyError?.contains("would not close") ?? false, r.keyError ?? "")
    }

    func testDriversRouteLogicAndStudioOneThroughAccessibility() {
        XCTAssertTrue(DAWDrivers.driver(.logic) is AXDAWDriver)
        XCTAssertTrue(DAWDrivers.driver(.studioOne) is AXDAWDriver)
        XCTAssertTrue(DAWDrivers.driver(.flStudio) is MidiFileDriver)
        XCTAssertTrue(DAWDrivers.driver(.proTools) is ProToolsDriver)
        XCTAssertTrue(AXPlans.plan(.reaper, bpm: 100, tonic: (0, false)).tempo.isEmpty)
    }
}

extension FakeAX {
    func also(_ f: (FakeAX) -> Void) -> FakeAX { f(self); return self }
}

final class PTFake {
    let app = FakeAX("AXApplication", title: "Pro Tools")
    let keys: FakeKeys
    var committedTempo: String?
    var committedKey: String?
    var pitched = "0"
    var tempoOpened = false
    var keyPressIgnored = false
    var shownKey: (root: String, minor: Bool) = ("C", false)
    var onKeyPress: (() -> Void)?

    static let majorSharps = ["C", "G", "D", "A", "E", "B", "F#", "C#"], majorFlats = ["C", "F", "Bb", "Eb", "Ab", "Db", "Gb", "Cb"]
    static let minorSharps = ["A", "E", "B", "F#", "C#", "G#", "D#", "A#"], minorFlats = ["A", "D", "G", "C", "F", "Bb", "Eb", "Ab"]

    init(addTempoButton: Bool, okInKeyDialog: Bool, pitchedOn: Bool, pitchedSticks: Bool, insertion: String, keys: FakeKeys) {
        self.keys = keys
        pitched = pitchedOn ? "1" : "0"
        let edit = FakeAX("AXWindow", title: "Edit: Session")
        app.wins = [edit]
        if addTempoButton {
            edit.add([FakeAX("AXTable", title: "Tempo", [FakeAX("AXButton", title: "Add Tempo Change").also { b in
                b.onPress = { [unowned self] _ in self.openTempo(insertion) }
            }])])
        }
        let addKey = FakeAX("AXMenuItem", title: "Add Key Change...")
        addKey.onPress = { [unowned self] _ in
            self.onKeyPress?()
            self.openKey(insertion, ok: okInKeyDialog, pitchedSticks: pitchedSticks)
        }
        app.bar = FakeAX("AXMenuBar", [FakeAX("AXMenuBarItem", title: "Event", [FakeAX("AXMenu", [FakeAX("AXMenuItem", title: "Tempo Operations"), addKey])])])
    }

    private func close(_ w: FakeAX) { app.wins.removeAll { $0 === w } }

    private func openTempo(_ insertion: String) {
        tempoOpened = true
        let w = FakeAX("AXWindow", title: "Tempo Change")
        let bpm = FakeAX("AXTextField", title: "NumericEntryText", value: " 120.0000").also { $0.identifier = ProToolsIDs.tempoBPM; $0.focused = true }
        keys.onType = { t in if bpm.focused { bpm.valueText = " \(t)" } }
        w.add([FakeAX("AXCheckBox", title: "Snap To Bar", value: "1"),
               FakeAX("AXStaticText", value: "Location:"), FakeAX("AXStaticText", value: "Resolution:"), FakeAX("AXStaticText", value: "BPM:"),
               FakeAX("AXTextField", title: "NumericEntryText", value: insertion).also { $0.identifier = ProToolsIDs.tempoLocation },
               bpm,
               FakeAX("AXButton", title: "Cancel").also { c in c.onPress = { [unowned self] _ in self.close(w) } },
               FakeAX("AXButton", title: "OK").also { o in o.onPress = { [unowned self] _ in
                   self.committedTempo = bpm.valueText?.trimmingCharacters(in: .whitespaces); self.close(w) } }])
        app.wins.append(w)
    }

    private func openKey(_ insertion: String, ok: Bool, pitchedSticks: Bool) {
        let w = FakeAX("AXWindow", title: "Key Change")
        var minor = shownKey.minor
        var selected = shownKey.root
        let table = FakeAX("AXTable", title: "Key Signature List")
        func fill() {
            let sharps = minor ? PTFake.minorSharps : PTFake.majorSharps, flats = minor ? PTFake.minorFlats : PTFake.majorFlats
            table.kids = []
            table.add(zip(sharps, flats).map { a, b in
                FakeAX("AXRow", [a, b].map { root in
                    let name = "\(root) \(minor ? "minor" : "major")"
                    return FakeAX("AXCell", [FakeAX("AXButton", title: root == selected ? "Selected. \(name)" : name).also { k in
                        k.onPress = { [unowned self] _ in
                            self.onKeyPress?()
                            guard !self.keyPressIgnored else { return }
                            selected = root; fill()
                        }
                    }])
                })
            })
        }
        fill()
        let major = FakeAX("AXRadioButton", title: "Major Keys", value: minor ? "0" : "1")
        let minorRadio = FakeAX("AXRadioButton", title: "Minor Keys", value: minor ? "1" : "0")
        major.onPress = { _ in minor = false; major.valueText = "1"; minorRadio.valueText = "0"; fill() }
        minorRadio.onPress = { _ in minor = true; minorRadio.valueText = "1"; major.valueText = "0"; fill() }
        w.add([FakeAX("AXStaticText", value: "to"), FakeAX("AXStaticText", value: "From"),
               FakeAX("AXTextField", title: "NumericEntryText", value: "    1| 1| 000").also { $0.identifier = "endt" },
               FakeAX("AXTextField", title: "NumericEntryText", value: insertion).also { $0.identifier = ProToolsIDs.keyFrom },
               FakeAX("AXCheckBox", title: "Edit Pitched Tracks:", value: pitched).also { c in
                   c.onPress = { [unowned self] c in if !pitchedSticks { c.valueText = c.valueText == "1" ? "0" : "1"; self.pitched = c.valueText ?? "0" } } },
               table, major, minorRadio,
               FakeAX("AXButton", title: "Cancel").also { c in c.onPress = { [unowned self] _ in self.close(w) } }])
        if ok {
            w.add([FakeAX("AXButton", title: "OK").also { o in o.onPress = { [unowned self] _ in
                self.committedKey = "\(selected) \(minor ? "minor" : "major")"; self.close(w) } }])
        }
        app.wins.append(w)
    }
}
