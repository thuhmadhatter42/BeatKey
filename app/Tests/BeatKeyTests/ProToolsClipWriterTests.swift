import XCTest
@testable import BeatKey

final class ProToolsClipWriterTests: XCTestCase {
    private let spot = CGPoint(x: 600, y: 600)
    private var steps: [String] = []

    private func app(title: String = "MIDI Editor: Song", undo: String = "Undo Move", tools: [FakeAX] = []) -> FakeAX {
        let editor = FakeAX("AXWindow", title: title, tools)
        editor.frame = CGRect(x: 200, y: 200, width: 1200, height: 700)
        let edit = FakeAX("AXWindow", title: "Edit: Song")
        edit.frame = CGRect(x: 0, y: 0, width: 1900, height: 1000)
        let app = FakeAX("AXApplication")
        app.wins = [editor, edit]
        app.bar = FakeAX("AXMenuBar", [FakeAX("AXMenuBarItem", title: "Edit", [FakeAX("AXMenu", [FakeAX("AXMenuItem", title: undo)])])])
        app.undoItem.onPress = { [weak self] _ in self?.steps.append("undo") }
        return app
    }

    private func writer(_ app: FakeAX, clickMakes: String? = nil, pasteMakes: String? = "Undo Paste", held: String = "ETool_PencilFreeHand") -> ProToolsClipWriter {
        let w = ProToolsClipWriter()
        w.pause = { _ in }
        w.isFront = { _ in true }
        w.insertion = { "1|1|000" }
        w.ptslTool = { ToolSwitch(held: held, selector: "ETool_Selector", from: "PTSL") { self.steps.append($0) } }
        w.click = { _ in self.steps.append("click"); if let clickMakes { app.undoItem.title = clickMakes } }
        w.pasteKey = { self.steps.append("paste"); if let pasteMakes { app.undoItem.title = pasteMakes } }
        return w
    }

    private func write(_ w: ProToolsClipWriter, _ app: FakeAX) throws {
        try w.write(ClipChord(notes: [60], bars: 1), at: spot, app: app, pid: 1)
    }

    func testOnlyAMidiEditorWindowInFrontTakesTheDrop() {
        let w = ProToolsClipWriter()
        w.pause = { _ in }
        XCTAssertTrue(w.editorContains(spot, in: app()))
        XCTAssertFalse(w.editorContains(spot, in: app(title: "Edit: Song")))
        XCTAssertFalse(w.editorContains(CGPoint(x: 100, y: 100), in: app()))
    }

    func testAFileProToolsTookItselfIsNeverPastedToo() {
        let a = app(), w = ProToolsClipWriter()
        w.pause = { _ in a.undoItem.title = "Undo Import MIDI" }
        XCTAssertFalse(w.editorContains(spot, in: a))
    }

    func testSelectorThenClickThenPasteThenTheUsersToolBack() throws {
        let a = app()
        try write(writer(a), a)
        XCTAssertEqual(steps, ["ETool_Selector", "click", "paste", "ETool_PencilFreeHand"])
    }

    func testASelectorAlreadyOnIsLeftAlone() throws {
        let a = app()
        try write(writer(a, held: "ETool_Selector"), a)
        XCTAssertEqual(steps, ["click", "paste"])
    }

    func testAClickThatDrewANoteIsUndoneAndNothingIsPasted() {
        let a = app()
        XCTAssertThrowsError(try write(writer(a, clickMakes: "Undo Insert Note"), a))
        XCTAssertEqual(steps, ["ETool_Selector", "click", "undo", "ETool_PencilFreeHand"])
    }

    func testAPasteThatDidNothingIsAnErrorAndTheToolStillComesBack() {
        let a = app()
        XCTAssertThrowsError(try write(writer(a, pasteMakes: nil), a))
        XCTAssertEqual(steps.last, "ETool_PencilFreeHand")
    }

    func testTheMidiEditorsOwnToolButtonComesFirst() throws {
        let pencil = FakeAX("AXButton", title: "Pencil tool", value: "Selected"), selector = FakeAX("AXButton", title: "Selector tool")
        pencil.onPress = { _ in self.steps.append("pencil") }
        selector.onPress = { _ in self.steps.append("selector") }
        let a = app(tools: [pencil, selector])
        try write(writer(a), a)
        XCTAssertEqual(steps, ["selector", "click", "paste", "pencil"])
    }

    func testPTSLToolIsReadSetAndPutBack() throws {
        var calls: [String] = []
        let tool = ProToolsDriver.EditTool(call: { command, body in
            calls.append("\(command.rawValue) \(body["edit_tool"] ?? "")")
            return ["current_setting": "ETool_SmartTool", "possible_settings": ["ETool_ZoomNormal", "ETool_Selector"]]
        })
        try tool.selector().holding {}
        XCTAssertEqual(calls, ["76 ", "77 ETool_Selector", "77 ETool_SmartTool"])
    }

    func testTheLogNeverNamesTheSession() {
        XCTAssertFalse(ProToolsEditor.describe(app(), at: spot).contains("Song"))
    }

    func testProToolsTakesOnlyAPasteCopiedWhileItWasInFront() {
        XCTAssertFalse(ProToolsClipWriter.shared.takesPaste(copiedInIt: false))
        XCTAssertTrue(ProToolsClipWriter.shared.takesPaste(copiedInIt: true))
        for copiedInIt in [false, true] {
            XCTAssertTrue(LogicClipWriter.shared.takesPaste(copiedInIt: copiedInIt) && LiveClipWriter.shared.takesPaste(copiedInIt: copiedInIt))
        }
    }

    func testAPasteIsPassedOnWithNoClickAndNoToolChange() throws {
        let a = app()
        try writer(a).write(ClipChord(notes: [60], bars: 1), at: nil, app: a, pid: 1)
        XCTAssertEqual(steps, ["paste"])
    }

    func testAPasteProToolsIgnoredIsAnError() {
        let a = app()
        XCTAssertThrowsError(try writer(a, pasteMakes: nil).write(ClipChord(notes: [60], bars: 1), at: nil, app: a, pid: 1))
    }

    func testAPasteOverAnEarlierPasteStillCounts() throws {
        let a = app(undo: "Undo Paste")
        try writer(a).write(ClipChord(notes: [60], bars: 1), at: nil, app: a, pid: 1)
        XCTAssertEqual(steps, ["paste"])
    }

    func testTheClipboardHoldsTheChordAsRawMidi() throws {
        let pb = NSPasteboard(name: .init("bk-chord-\(UUID().uuidString)"))
        defer { pb.releaseGlobally() }
        XCTAssertTrue(ChordClip.put(ClipChord(notes: [60, 64], bars: 1), on: pb))
        XCTAssertEqual(pb.data(forType: ChordClip.pasteboardMidiType)?.prefix(4), Data("MThd".utf8))
    }
}

private extension FakeAX {
    var undoItem: FakeAX { bar!.kids[0].kids[0].kids[0] }
}
