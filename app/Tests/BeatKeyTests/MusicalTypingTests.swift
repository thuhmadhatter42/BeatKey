import AppKit
import XCTest
@testable import BeatKey

final class MusicalTypingTests: XCTestCase {
    func testLogicLayout() {
        // A W S E D F T G Y H U J K (ANSI key codes) = C..B, C above
        let codes: [UInt16] = [0, 13, 1, 14, 2, 3, 17, 5, 16, 4, 32, 38, 40]
        for (i, c) in codes.enumerated() {
            XCTAssertEqual(MusicalTyping.action(keyCode: c, modifiers: []), .note(i))
        }
        XCTAssertEqual(MusicalTyping.action(keyCode: 6, modifiers: []), .octaveDown)
        XCTAssertEqual(MusicalTyping.action(keyCode: 7, modifiers: []), .octaveUp)
        XCTAssertEqual(MusicalTyping.action(keyCode: 49, modifiers: []), .toggleMode)
        XCTAssertNil(MusicalTyping.action(keyCode: 15, modifiers: []))      // R: not a note
    }

    /// J 2026-11-05 17:41: the window and popover open with the empty link field focused, and
    /// that used to refuse every key.
    func testFocusDecision() {
        typealias D = PlayToFind.Decision
        XCTAssertEqual(PlayToFind.decide(action: .note(0), ourWindow: true, windowIsKey: true, editingText: ""), D.play,
                       "empty link field with the caret: the keys play")
        XCTAssertEqual(PlayToFind.decide(action: .note(0), ourWindow: true, windowIsKey: true, editingText: nil), D.play)
        XCTAssertEqual(PlayToFind.decide(action: .note(0), ourWindow: true, windowIsKey: true, editingText: "https://you"), D.ignore("text field has text"))
        XCTAssertEqual(PlayToFind.decide(action: .sendAutoTune, ourWindow: true, windowIsKey: true, editingText: "https://you"), D.play)
        XCTAssertEqual(PlayToFind.decide(action: .note(0), ourWindow: false, windowIsKey: true, editingText: nil), D.ignore("not Beat Key's window or popover"))
        XCTAssertEqual(PlayToFind.decide(action: .note(0), ourWindow: true, windowIsKey: false, editingText: nil), D.ignore("window not key"))
        XCTAssertEqual(PlayToFind.noteName(60), "C4")
        XCTAssertEqual(PlayToFind.noteName(61), KeyChoice.keyName(1, minor: false) + "4")
    }

    func testOurWindowIsTheMainWindowOrPopoverNeverAPanel() {
        let w = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        w.title = Brand.name
        XCTAssertTrue(PlayToFind.isOurWindow(w))
        w.title = "Settings"
        XCTAssertFalse(PlayToFind.isOurWindow(w))
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        panel.title = Brand.name
        XCTAssertFalse(PlayToFind.isOurWindow(panel))
        XCTAssertFalse(PlayToFind.isOurWindow(nil))
    }

    func testEditingTextReadsTheFocusedField() {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.titled], backing: .buffered, defer: true)
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 100, height: 22))
        w.contentView?.addSubview(f)
        XCTAssertNil(PlayToFind.editingText(w), "nothing has the caret")
        f.stringValue = "abc"
        w.makeFirstResponder(f)
        XCTAssertEqual(PlayToFind.editingText(w), "abc")
    }

    func testShortcutsAreNotNotes() {
        XCTAssertEqual(MusicalTyping.action(keyCode: 0, modifiers: [.command, .shift]), .sendAutoTune)
        XCTAssertNil(MusicalTyping.action(keyCode: 0, modifiers: [.command]))            // ⌘A
        XCTAssertNil(MusicalTyping.action(keyCode: 1, modifiers: [.control]))
        XCTAssertNil(MusicalTyping.action(keyCode: 0, modifiers: [.control, .option, .command]))
        XCTAssertEqual(MusicalTyping.action(keyCode: 0, modifiers: [.capsLock]), .note(0))
    }

    func testModeIsTheAnalyzersHigherScore() {
        let keys = [("Fm", 60), ("Ab", 25), ("Abm", 10)]
        XCTAssertTrue(MusicalTyping.minor(forRoot: 5, keys: keys))     // F: only Fm listed
        XCTAssertFalse(MusicalTyping.minor(forRoot: 8, keys: keys))    // Ab 25 > Abm 10
        XCTAssertTrue(MusicalTyping.minor(forRoot: 2, keys: keys))     // D: not listed, top key is minor
        XCTAssertFalse(MusicalTyping.minor(forRoot: 2, keys: []))
    }

    func testLastNoteIsTheRootAndSpaceFlips() {
        var s = PlayState()
        let keys = [("Fm", 60), ("Ab", 25), ("Cm", 10)]
        XCTAssertEqual(s.press(0, keys: keys), 60)
        XCTAssertEqual(s.press(8, keys: keys), 68)
        XCTAssertEqual(s.key, "Ab")
        XCTAssertTrue(s.toggle(shownKey: "Fm"))
        XCTAssertEqual(s.key, "G#m")
        s.octave(true)
        XCTAssertEqual(s.press(12, keys: keys), 84)    // K in the octave up = C
        XCTAssertEqual(s.key, "Cm")
    }

    func testSpaceWithoutARootFlipsTheShownKey() {
        var s = PlayState()
        XCTAssertFalse(s.toggle(shownKey: nil))
        XCTAssertTrue(s.toggle(shownKey: "Ebm"))
        XCTAssertEqual(s.key, "Eb")
    }

    func testOctaveStaysInRange() {
        var s = PlayState()
        for _ in 0..<10 { s.octave(false) }
        XCTAssertEqual(s.octaveC, PlayState.lowestC)
        for _ in 0..<10 { s.octave(true) }
        XCTAssertEqual(s.octaveC, PlayState.highestC)
    }
}
