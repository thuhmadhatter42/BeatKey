import XCTest
@testable import BeatKey

final class ChordInTests: XCTestCase {
    private func roll(midiIn: Bool) -> FakeAX {
        let group = FakeAX("AXGroup", desc: "Piano Roll", [FakeAX("AXGroup")])
        group.frame = CGRect(x: 412, y: 597, width: 2148, height: 483)
        group.kids[0].frame = CGRect(x: 412, y: 634, width: 2148, height: 37)
        if midiIn {
            let box = FakeAX("AXCheckBox", desc: "MIDI In   ⌥I", value: "0")
            box.frame = CGRect(x: 736, y: 642, width: 30, height: 20)
            group.kids[0].add([box])
        }
        let app = FakeAX("AXApplication")
        app.wins = [FakeAX("AXWindow", title: "Untitled - Tracks", [group])]
        return app
    }

    func testDropCountsOnlyInsideThePianoRoll() {
        let app = roll(midiIn: true)
        XCTAssertTrue(LogicClipWriter.shared.editorContains(CGPoint(x: 1200, y: 850), in: app))
        XCTAssertFalse(LogicClipWriter.shared.editorContains(CGPoint(x: 1200, y: 220), in: app))
    }

    func testMidiInIsFoundWhateverItsShortcutAndMissingInSimplifiedMode() {
        XCTAssertNotNil(LogicRoll.midiIn(in: LogicRoll.groups(in: roll(midiIn: true))[0]))
        XCTAssertNil(LogicRoll.midiIn(in: LogicRoll.groups(in: roll(midiIn: false))[0]))
    }

    func testPasteGoesToTheRollOnlyWhenTheRollHasFocus() {
        let app = roll(midiIn: true)
        let area = FakeAX("AXLayoutArea")
        (app.find("Piano Roll"))?.add([area])
        app.focusedNode = area
        XCTAssertTrue(LogicRoll.hasFocus(app))
        app.focusedNode = FakeAX("AXLayoutArea", desc: "Tracks contents")
        XCTAssertFalse(LogicRoll.hasFocus(app))
    }

    func testFocusClickLandsOnNoControl() throws {
        let r = LogicRoll.groups(in: roll(midiIn: true))[0]
        let box = try XCTUnwrap(LogicRoll.midiIn(in: r))
        let at = try XCTUnwrap(LogicRoll.focusPoint(in: r, beside: box))
        XCTAssertFalse(try XCTUnwrap(box.frame).contains(at))
        XCTAssertEqual(at.y, 652.5)
        XCTAssertNil(LogicRoll.widestGap(in: 0...20, around: [CGRect(x: 0, y: 0, width: 15, height: 9)]))
    }

    func testDropSpotKeepsItsTimeAndAvoidsNotes() throws {
        let r = LogicRoll.groups(in: roll(midiIn: true))[0] as! FakeAX
        let ruler = FakeAX("AXGroup", desc: "Piano Roll time ruler")
        ruler.frame = CGRect(x: 688, y: 671, width: 1800, height: 44)
        let note = FakeAX("AXLayoutItem")
        note.frame = CGRect(x: 1000, y: 840, width: 400, height: 16)
        let area = FakeAX("AXLayoutArea", desc: "Piano Roll", [note])
        area.frame = CGRect(x: 688, y: -382, width: 4000, height: 2048)
        r.add([ruler, area])
        XCTAssertEqual(LogicRoll.emptySpot(at: CGPoint(x: 1500, y: 848), in: r), CGPoint(x: 1500, y: 848))
        let moved = try XCTUnwrap(LogicRoll.emptySpot(at: CGPoint(x: 1200, y: 848), in: r))
        XCTAssertEqual(moved.x, 1200)
        XCTAssertFalse(try XCTUnwrap(note.frame).contains(moved))
        XCTAssertNil(LogicRoll.emptySpot(at: CGPoint(x: 500, y: 848), in: r))
    }

    func testTempoQuestionIsAnsweredNoAndOtherDialogsAreLeftAlone() {
        let app = FakeAX("AXApplication")
        let no = FakeAX("AXButton", title: "No")
        app.wins = [FakeAX("AXWindow", [FakeAX("AXStaticText", value: "Save changes?"), no])]
        XCTAssertNil(LogicRoll.tempoRefusal(in: app))
        app.wins = [FakeAX("AXWindow", [FakeAX("AXStaticText", value: "Also import tempo information?"), no])]
        XCTAssertTrue(LogicRoll.tempoRefusal(in: app) === no)
    }

    func testCopyingInTheDawPutsCommandVBackToNormal() {
        XCTAssertTrue(ChordPaste.isCopy(key: 8, flags: .maskCommand, mark: 0))
        XCTAssertTrue(ChordPaste.isCopy(key: 7, flags: .maskCommand, mark: 0))
        XCTAssertFalse(ChordPaste.isCopy(key: 8, flags: [], mark: 0))
        XCTAssertFalse(ChordPaste.isCopy(key: 9, flags: .maskCommand, mark: 0))
        XCTAssertFalse(ChordPaste.isCopy(key: 8, flags: .maskCommand, mark: ChordPaste.passMark))
    }

    private func taken(after key: CGKeyCode, _ flags: CGEventFlags, in writer: ClipWriter, typing: Bool = false) throws -> (taken: Bool, pasted: Int) {
        let paste = ChordPaste()
        paste.frontPid = { 1 }
        paste.writer = { _ in writer }
        paste.changeCount = { 1 }
        paste.mayListen = { false }
        paste.typing = { _ in typing }
        var pasted = 0
        paste.arm(ClipChord(notes: [60], bars: 1), change: 1) { _, _ in pasted += 1 }
        func press(_ key: CGKeyCode, _ flags: CGEventFlags) throws -> Bool {
            let event = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true))
            event.flags = flags
            return paste.takes(.keyDown, event)
        }
        XCTAssertFalse(try press(key, flags), "the copy key itself always goes to the DAW")
        let taken = try press(ChordPaste.vKey, .maskCommand)
        return (taken, pasted)
    }

    func testAPlainCopyOrCutInProToolsGivesCommandVBack() throws {
        let copies: [(CGKeyCode, CGEventFlags)] = [(8, []), (7, []), (8, .maskControl), (7, .maskControl), (8, .maskCommand)]
        for (key, flags) in copies {
            let got = try taken(after: key, flags, in: ProToolsClipWriter.shared)
            XCTAssertFalse(got.taken, "key \(key) flags \(flags.rawValue)")
            XCTAssertEqual(got.pasted, 0, "key \(key) flags \(flags.rawValue)")
        }
    }

    func testTypingACOrAnXInAProToolsNameFieldKeepsTheChordOnCommandV() throws {
        for key: CGKeyCode in [8, 7] {
            XCTAssertTrue(try taken(after: key, [], in: ProToolsClipWriter.shared, typing: true).taken, "key \(key)")
        }
        XCTAssertFalse(try taken(after: 8, .maskCommand, in: ProToolsClipWriter.shared, typing: true).taken)
    }

    func testAPlainCOutsideProToolsLeavesTheChordOnCommandV() throws {
        for writer: ClipWriter in [LogicClipWriter.shared, LiveClipWriter.shared] {
            let got = try taken(after: 8, [], in: writer)
            XCTAssertTrue(got.taken, writer.daw.name)
            XCTAssertEqual(got.pasted, 1, writer.daw.name)
        }
    }

    func testOnlyAPlainCommandVIsTaken() {
        XCTAssertTrue(ChordPaste.isPaste(key: 9, flags: .maskCommand, mark: 0))
        XCTAssertFalse(ChordPaste.isPaste(key: 9, flags: [.maskCommand, .maskShift], mark: 0))
        XCTAssertFalse(ChordPaste.isPaste(key: 9, flags: .maskCommand, mark: ChordPaste.passMark))
        XCTAssertFalse(ChordPaste.isPaste(key: 8, flags: .maskCommand, mark: 0))
    }
}
