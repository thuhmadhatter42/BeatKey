import AppKit
import SwiftUI
import XCTest
@testable import BeatKey

/// Help mode: the setting, the tip decision, the placement and the one table of help lines.
final class HelpTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let name = TestPrefs.name("help-tests-")
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    // MARK: the setting

    func testHelpModeDefaultsOff() {
        XCTAssertFalse(HelpSettings(defaults: freshDefaults()).isOn)
        XCTAssertFalse(PocketState().help)
    }

    func testHelpModePersists() {
        let d = freshDefaults()
        let a = HelpSettings(defaults: d)
        a.toggle(from: "test")
        XCTAssertTrue(a.isOn)
        XCTAssertTrue(d.bool(forKey: HelpSettings.key))
        XCTAssertEqual(HelpSettings.key, "helpMode")
        XCTAssertTrue(HelpSettings(defaults: d).isOn, "a new launch reads it back")
        a.isOn = false
        XCTAssertFalse(HelpSettings(defaults: d).isOn)
    }

    func testJunkStoredValueStartsOff() {
        let d = freshDefaults()
        d.set("yes please", forKey: HelpSettings.key)
        XCTAssertFalse(HelpSettings(defaults: d).isOn)
    }

    // MARK: the decision

    func testNativeTooltipStepsAsideInHelpMode() {
        XCTAssertEqual(HelpTipLogic.nativeTooltip("New song · reset", helpOn: false), "New song · reset")
        XCTAssertEqual(HelpTipLogic.nativeTooltip("New song · reset", helpOn: true), "")
    }

    func testFaceplateHasNoBareNativeTooltips() throws {
        // every tooltip on the faceplate goes through .nativeHelp, so help mode can silence it
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../Sources/BeatKey").standardized
        for name in ["Face/PocketView.swift", "Face/HarmonyView.swift", "Faceplate/FaceplateView.swift", "Face/FaceplateFace.swift",
                     "Face/LCD.swift", "Face/Controls.swift", "Face/Chassis.swift", "Face/Help.swift", "HelpApp.swift"] {
            let text = try String(contentsOf: src.appendingPathComponent(name), encoding: .utf8)
            let bare = text.components(separatedBy: "\n").filter { $0.trimmingCharacters(in: .whitespaces).hasPrefix(".help(") }
            XCTAssertEqual(bare, [], "\(name) has a bare .help(")
        }
    }

    // MARK: the placement

    /// Where the app puts a card: HelpTipLogic.plan, the one placement FloatingHelpCard calls, from a fresh side
    /// (no memory of the last mouse move). With no control (`follow`), the card only follows the mouse.
    static func origin(cursor p: CGPoint, card: CGSize, in bounds: CGSize,
                       control: CGRect? = nil, avoiding others: [CGRect] = []) -> CGPoint {
        var side = HelpTipLogic.FollowSide()
        return HelpTipLogic.plan(cursor: p, card: card, in: bounds, control: control ?? .null, avoiding: others,
                                 follow: control == nil, side: &side).origin
    }

    // MARK: the table

    func testEveryHelpLineIsShortAndFilled() {
        XCTAssertGreaterThanOrEqual(HelpText.all.count, 40)
        for t in HelpText.all {
            XCTAssertFalse(t.title.isEmpty)
            XCTAssertFalse(t.body.trimmingCharacters(in: .whitespaces).isEmpty, t.title)
            XCTAssertLessThanOrEqual(t.body.count, HelpTip.maxBody, t.title)
            XCTAssertLessThanOrEqual(t.body.count, 60, t.title)   // Board Talk (docs/BOARD-TALK.md)
        }
        XCTAssertEqual(HelpText.problems(), [])
    }

    /// Board Talk (docs/BOARD-TALK.md): no filler words, and the pin tips say pin / unpin.
    func testBoardTalkBansFillerAndSaysPin() {
        for t in HelpText.all {
            let b = t.body.lowercased()
            for w in ["please", "simply", "easily", "you can", "allows you", "lets you", "in order to"] {
                XCTAssertFalse(b.contains(w), "\(t.title): \"\(w)\"")
            }
            XCTAssertFalse(b.contains("manual"), "\(t.title): J says pin")
        }
        XCTAssertTrue(HelpText.topKeys.body.contains("pin") && HelpText.topKeys.body.contains("unpin"))
        XCTAssertTrue(HelpText.keyWheel.body.contains("pin"))
        XCTAssertEqual(HelpText.manualReset.body, "Click to unpin.")
    }

    func testProblemsAreCaught() {
        let bad = [HelpTip(title: "A", body: ""), HelpTip(title: "B", body: String(repeating: "x", count: 61)),
                   HelpTip(title: "C", body: "ok"), HelpTip(title: "C", body: "ok")]
        XCTAssertEqual(HelpText.problems(bad).count, 3)
    }

    /// Click-to-respell is gone (2026-11-10): the KEY tip promises no click on the key.
    func testKeyTipDoesNotOfferRespelling() {
        XCTAssertEqual(HelpText.keyDial.body, "The song's key. Ring and % show how sure Beat Key is.")
        for t in HelpText.all {
            XCTAssertFalse(t.body.lowercased().contains("respell"), t.title)
            XCTAssertFalse(t.body.lowercased().contains("sharp or flat"), t.title)
        }
    }

    func testChordsTipCarriesTheClickDragLine() {
        // the always-on "CLICK = HEAR · DRAG = MIDI" moved into the tip
        XCTAssertTrue(HelpText.chords.body.contains("Click to hear and copy"))
        XCTAssertTrue(HelpText.chords.body.contains("Drag into a track or MIDI editor"))
    }

    func testKeyboardTipMatchesMusicalTyping() {
        // A = C and Space toggles, as PlayToFind does
        XCTAssertEqual(MusicalTyping.action(keyCode: MusicalTyping.aKey, modifiers: []), .note(0))
        XCTAssertEqual(MusicalTyping.action(keyCode: MusicalTyping.space, modifiers: []), .toggleMode)
        XCTAssertTrue(HelpText.keyboard.body.contains("A W S E D F T G Y H U J K"))
        XCTAssertTrue(HelpText.keysMode.body.contains("Space"))
    }

    // MARK: the help audit of 2026-11-17

    private var sourceDir: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../Sources/BeatKey").standardized
    }

    private func source(_ name: String) throws -> String {
        try String(contentsOf: sourceDir.appendingPathComponent(name), encoding: .utf8)
    }

    /// Every control has a tip, and no two controls share a legend (title).
    func testEveryTipIsFilledAndUnique() {
        let ids = HelpText.all.map { $0.id }
        XCTAssertEqual(ids.count, Set(ids).count, "a tip title is used twice")
        for t in HelpText.all {
            XCTAssertFalse(t.title.trimmingCharacters(in: .whitespaces).isEmpty)
            XCTAssertFalse(t.body.trimmingCharacters(in: .whitespaces).isEmpty, t.title)
        }
        XCTAssertEqual(HelpText.problems(), [])
        for s in HelpText.sections { XCTAssertFalse(s.tips.isEmpty, s.title) }
    }

    /// The help window draws the same table the hover cards read: every entry, nothing extra.
    func testHelpWindowListsEveryEntry() {
        let rows = HelpWindowContent.rows()
        XCTAssertEqual(rows.count, HelpText.all.count)
        for t in HelpText.all {
            XCTAssertTrue(rows.contains { $0.title == t.title && $0.body == t.body }, "\(t.title) is missing from the help window")
        }
        let areas = Set(rows.map { $0.section })
        for a in ["Window and pocket: the readout", "Menu bar pocket only", "Beat Key Mini", "Settings", "Permissions guide",
                  "Doctor", "Keys and shortcuts"] {
            XCTAssertTrue(areas.contains(a), a)
        }
    }

    /// A tip a view uses must be in the table the window draws (no tip that only hovers).
    func testEveryTipUsedByAViewIsInTheSections() throws {
        let help = try source("HelpApp.swift")
        let start = try XCTUnwrap(help.range(of: "static var sections"))
        let end = try XCTUnwrap(help.range(of: "static var all"))
        let block = String(help[start.lowerBound..<end.lowerBound])
        let skip: Set<String> = ["all", "sections", "problems", "checkAtLaunch", "permission", "manualLocked", "manualWheelReset", "maxBody",
                                  // a chord's native tooltip and accessibility hint: strings, not help-window tips
                                  "chordTip", "chordHint"]
        let re = try NSRegularExpression(pattern: "HelpText\\.([A-Za-z]+)")
        let fm = FileManager.default
        var checked = 0
        for case let f as String in fm.enumerator(atPath: sourceDir.path) ?? NSEnumerator() where f.hasSuffix(".swift") {
            let text = try source(f)
            for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                let name = (text as NSString).substring(with: m.range(at: 1))
                if skip.contains(name) { continue }
                XCTAssertTrue(block.range(of: "\\b\(name)\\b", options: .regularExpression) != nil, "\(f): HelpText.\(name) is not in HelpText.sections")
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 40)
    }

    func testKeyboardTipMentionsTheOctaveKeys() {
        XCTAssertEqual(MusicalTyping.action(keyCode: MusicalTyping.zKey, modifiers: []), .octaveDown)
        XCTAssertEqual(MusicalTyping.action(keyCode: MusicalTyping.xKey, modifiers: []), .octaveUp)
        let b = HelpText.keyboard.body
        XCTAssertTrue(b.contains("Z"), b)
        XCTAssertTrue(b.contains("X"), b)
        XCTAssertTrue(HelpText.keysOctave.body.contains("Z") && HelpText.keysOctave.body.contains("X"))
    }

    /// The tip and the Reading-menu item read one constant, so they cannot drift.
    func testAutoTuneTipShortcutIsTheMenuShortcut() throws {
        XCTAssertEqual(AutoTuneSend.shortcutDisplay, "⌃⌥⌘A")
        XCTAssertTrue(HelpText.autoTune.body.contains(AutoTuneSend.shortcutDisplay), HelpText.autoTune.body)
        XCTAssertTrue(HelpText.keysAutoTune.body.contains(AutoTuneSend.shortcutDisplay))
        XCTAssertFalse(HelpText.autoTune.body.contains("⇧⌘A"))
        let menu = try source("AutoTuneSend.swift")
        XCTAssertTrue(menu.contains(".quickKey(\"sendAutoTune\")"),
                      "the menu item must take its shortcut from the same Quick Keys row as the tip")
        XCTAssertFalse(menu.contains(".keyboardShortcut("), "no literal shortcut: the row is the only copy")
    }

    func testLoginHasItsOwnTip() throws {
        XCTAssertNotEqual(HelpText.login, HelpText.download)
        XCTAssertEqual(HelpText.login.title, Faceplate.loginCapLabel)
        XCTAssertTrue(HelpText.login.body.lowercased().contains("age-restricted"))
        XCTAssertFalse(HelpText.login.body.lowercased().contains("mp3"))
        // both surfaces pick it for the login cap
        XCTAssertTrue(try source("Face/PocketView.swift").contains("login ? HelpText.login : HelpText.download"))
    }

    func testPagingArrowsAndReadoutHaveTips() throws {
        XCTAssertTrue(HelpText.all.contains(HelpText.prevFile))
        XCTAssertTrue(HelpText.all.contains(HelpText.nextFile))
        XCTAssertTrue(HelpText.all.contains(HelpText.readout))
        XCTAssertTrue(try source("Face/PocketView.swift").contains(".helpTip(glyph == \"‹\" ? HelpText.prevFile : HelpText.nextFile)"))
        XCTAssertTrue(try source("Face/LCD.swift").contains(".helpTip(state.surface == .bar ? HelpText.dropZone : HelpText.readout)"))
    }

    func testSettingsPermissionsAndDoctorHaveEntries() throws {
        let titles = Set(HelpText.all.map { $0.title })
        for k in PermissionKind.allCases { XCTAssertTrue(titles.contains(k.title.uppercased()), k.title) }
        for t in [HelpText.settingsListenTo, HelpText.settingsStartOver, HelpText.settingsOpenAtLogin, HelpText.settingsShortcuts,
                  HelpText.settingsHighContrast, HelpText.permissionGuide, HelpText.runDoctor, HelpText.doctorResult] {
            XCTAssertTrue(HelpText.all.contains(t), t.title)
        }
        XCTAssertTrue(try source("Settings.swift").contains(".helpTipLayer()"))
        XCTAssertTrue(try source("Permissions/PermissionGuideWindow.swift").contains(".helpTipLayer()"))
    }

    /// Help › Beat Key Help opens the in-app window (⌘?), Help Mode lives in the Help menu, not View.
    func testHelpMenuHasTheWindowAndTheToggle() throws {
        let app = try source("BeatKeyApp.swift")
        let help = try XCTUnwrap(app.range(of: "CommandGroup(replacing: .help)"))
        let rest = String(app[help.upperBound...])
        let body = String(rest[..<(rest.range(of: "// The app menu says")!.lowerBound)])
        XCTAssertTrue(body.contains("HelpWindow.shared.open"))
        XCTAssertTrue(body.contains(".keyboardShortcut(\"?\", modifiers: .command)"))
        XCTAssertTrue(body.contains("Toggle(\"Help Mode\""))
        let before = String(app[..<help.lowerBound])
        XCTAssertFalse(before.contains("Toggle(\"Help Mode\""), "Help Mode must not stay in the View menu")
        XCTAssertEqual(Brand.help, "Beat Key Help")
    }

    /// The standard Help item (read from a probe app, 2026-11-17): showHelp:, "?", Command only.
    func testHelpItemIsAppKitsStandardOne() {
        let bar = NSMenu()
        let helpMenu = NSMenu(title: "Help")
        let item = NSMenuItem(title: Brand.help, action: Selector(("menuAction:")), keyEquivalent: "")
        helpMenu.addItem(item)
        helpMenu.addItem(NSMenuItem(title: "Help Mode", action: nil, keyEquivalent: ""))
        let top = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
        top.submenu = helpMenu
        bar.addItem(top)
        XCTAssertTrue(HelpMenuItem.shared.apply(to: bar))
        XCTAssertEqual(item.action, NSSelectorFromString("showHelp:"))
        XCTAssertTrue(item.target === HelpMenuItem.shared)
        XCTAssertEqual(item.keyEquivalent, "?")
        XCTAssertEqual(item.keyEquivalentModifierMask, .command)
        XCTAssertTrue(HelpMenuItem.shared.responds(to: NSSelectorFromString("showHelp:")))
        // a second pass changes nothing (the menu-change notifications must settle)
        XCTAssertTrue(HelpMenuItem.shared.apply(to: bar))
        XCTAssertEqual(item.keyEquivalentModifierMask, .command)
    }

    func testHelpItemMissingIsLogged() throws {
        let src = try source("HelpMenuItem.swift")
        XCTAssertTrue(src.contains("AppLog.log(\"FAILED to attach the Help shortcut"))
        XCTAssertFalse(HelpMenuItem.shared.apply(to: NSMenu()))
        XCTAssertFalse(HelpMenuItem.shared.apply(to: nil))
        let app = try source("BeatKeyApp.swift")
        XCTAssertTrue(app.contains("HelpMenuItem.shared.install()"))
    }

    func testHelpWindowErrorsGoToTheAppLog() throws {
        let w = try source("HelpWindow.swift")
        XCTAssertTrue(w.contains("AppLog.log(\"FAILED to show the help window"))
        XCTAssertTrue(w.contains("AppLog.log(\"FAILED to build the help window"))
        // under test nothing opens, so a test run never pops a window
        HelpWindow.shared.open(why: "test")
    }

    // MARK: the card keeps off the neighbours

    /// The new rule (J 2026-11-22), checked the same way everywhere: the card is inside the surface
    /// margins, never over the hovered control, never over the pointer, and its nearest edge is
    /// within `reach` of the pointer (never up by a far-away header).
    private func assertCardAtThePointer(_ o: CGPoint, card: CGSize, bounds: CGSize, control: CGRect, pointer p: CGPoint,
                                        reach: CGFloat = 40, measuredFrom: CGRect? = nil, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let r = CGRect(origin: o, size: card), m = HelpTipLogic.margin
        XCTAssertGreaterThanOrEqual(r.minX, m - 0.001, "\(what): card \(r) leaves the surface", file: file, line: line)
        XCTAssertGreaterThanOrEqual(r.minY, m - 0.001, "\(what): card \(r) leaves the surface", file: file, line: line)
        XCTAssertLessThanOrEqual(r.maxX, bounds.width - m + 0.001, "\(what): card \(r) leaves the surface", file: file, line: line)
        XCTAssertLessThanOrEqual(r.maxY, bounds.height - m + 0.001, "\(what): card \(r) leaves the surface", file: file, line: line)
        XCTAssertFalse(r.intersects(control), "\(what): card \(r) covers its own control \(control)", file: file, line: line)
        XCTAssertFalse(r.intersects(HelpTipLogic.cursorRect(p)), "\(what): card \(r) covers the pointer \(p)", file: file, line: line)
        let from = measuredFrom ?? CGRect(origin: p, size: .zero)
        let d = hypot(max(r.minX - from.maxX, 0, from.minX - r.maxX), max(r.minY - from.maxY, 0, from.minY - r.maxY))
        XCTAssertLessThanOrEqual(d, reach, "\(what): card \(r) is \(Int(d)) pt from \(measuredFrom == nil ? "the pointer \(p)" : "its control \(from)")",
                                 file: file, line: line)
    }

    /// Down-right of the pointer is taken by neighbours: the card moves to a spot touching the
    /// pointer's control (here above it), never across the surface, and covers no neighbour.
    func testCardStaysAtThePointerWhenANeighbourIsInTheWay() {
        let bounds = CGSize(width: 552, height: 700)
        let card = CGSize(width: 212, height: 60)
        let download = CGRect(x: 400, y: 200, width: 140, height: 36)
        let findKey = CGRect(x: 400, y: 244, width: 140, height: 36)     // right under it
        let link = CGRect(x: 20, y: 200, width: 372, height: 36)         // right beside it
        let listen = CGRect(x: 20, y: 288, width: 200, height: 36)
        let others = [download, findKey, link, listen]
        for cursor in [CGPoint(x: 470, y: 215), CGPoint(x: 430, y: 220)] {
            let o = HelpTests.origin(cursor: cursor, card: card, in: bounds, control: download, avoiding: others)
            assertCardAtThePointer(o, card: card, bounds: bounds, control: download, pointer: cursor, "download \(cursor)")
            for n in [findKey, link, listen] { XCTAssertFalse(CGRect(origin: o, size: card).intersects(n), "card covers \(n)") }
        }
    }

    /// Nothing adjacent is clear: the card still sits at the pointer and covers the neighbour
    /// (normal tooltip behaviour) rather than jumping to an empty corner of the surface.
    func testCardCoversANeighbourRatherThanLeaveThePointer() {
        let bounds = CGSize(width: 600, height: 500)
        let card = CGSize(width: 212, height: 60)
        let control = CGRect(x: 100, y: 200, width: 100, height: 30)
        let below = CGRect(x: 0, y: 236, width: 600, height: 80)         // full-width bands above and below
        let above = CGRect(x: 0, y: 130, width: 600, height: 64)
        let side = CGRect(x: 210, y: 196, width: 380, height: 40)        // and a block right beside it
        let cursor = CGPoint(x: 120, y: 215)
        let o = HelpTests.origin(cursor: cursor, card: card, in: bounds, control: control,
                                        avoiding: [control, below, above, side])
        assertCardAtThePointer(o, card: card, bounds: bounds, control: control, pointer: cursor, "boxed in")
    }

    func testCardFollowsTheMouseWhenNothingIsInTheWay() {
        let bounds = CGSize(width: 1000, height: 700)
        let card = CGSize(width: 212, height: 60)
        let control = CGRect(x: 100, y: 100, width: 80, height: 30)
        let p = CGPoint(x: 178, y: 110)     // at the control's right edge: down-right of the pointer is clear
        XCTAssertEqual(HelpTests.origin(cursor: p, card: card, in: bounds, control: control, avoiding: [control]),
                       HelpTests.origin(cursor: p, card: card, in: bounds))
        // deeper inside, the same card would sit on the control it explains: it moves off
        let inside = CGPoint(x: 120, y: 110)
        let o = HelpTests.origin(cursor: inside, card: card, in: bounds, control: control, avoiding: [control])
        XCTAssertFalse(CGRect(origin: o, size: card).intersects(control))
    }

    func testCardStaysInsideWhenControlsFillTheSurface() {
        let bounds = CGSize(width: 376, height: 620)
        let card = CGSize(width: 212, height: 60)
        var rects: [CGRect] = []
        for y in stride(from: 0.0, to: 620.0, by: 40) { rects.append(CGRect(x: 0, y: y, width: 376, height: 36)) }
        for r in rects {
            let p = CGPoint(x: r.midX, y: r.midY)
            let o = HelpTests.origin(cursor: p, card: card, in: bounds, control: r, avoiding: rects)
            assertCardAtThePointer(o, card: card, bounds: bounds, control: r, pointer: p, "row \(Int(r.minY))")
        }
    }

    // MARK: the card stays at the pointer (J 2026-11-22; before that, 11-17: never over a control)

    /// The explainable controls of the real window (default size, a reading with 3 files), as the layer reports them.
    static let windowFrames: [CGRect] = [
        CGRect(x: 419.5, y: 42.5, width: 58.5, height: 13.0),
        CGRect(x: 48.0, y: 131.0, width: 186.0, height: 80.0),
        CGRect(x: 48.0, y: 223.0, width: 264.0, height: 16.0),
        CGRect(x: 48.0, y: 245.0, width: 104.5, height: 12.0),
        CGRect(x: 390.5, y: 195.0, width: 27.5, height: 16.0),
        CGRect(x: 375.0, y: 215.0, width: 58.5, height: 12.0),
        CGRect(x: 328.0, y: 109.0, width: 152.0, height: 152.0),
        CGRect(x: 402.0, y: 266.0, width: 78.0, height: 20.0),
        CGRect(x: 48.0, y: 294.0, width: 432.0, height: 33.0),
        CGRect(x: 48.0, y: 339.0, width: 432.0, height: 96.0),
        CGRect(x: 48.0, y: 443.0, width: 432.0, height: 16.0),
        CGRect(x: 48.0, y: 467.0, width: 432.0, height: 12.0),
        CGRect(x: 28.0, y: 511.0, width: 308.0, height: 36.0),
        CGRect(x: 348.0, y: 512.0, width: 152.0, height: 34.0),
        CGRect(x: 28.0, y: 555.0, width: 308.0, height: 36.0),
        CGRect(x: 348.0, y: 556.0, width: 152.0, height: 34.0),
        CGRect(x: 28.0, y: 599.0, width: 182.0, height: 36.0),
        CGRect(x: 222.0, y: 600.0, width: 72.0, height: 34.0),
        CGRect(x: 302.0, y: 600.0, width: 34.0, height: 34.0),
        CGRect(x: 348.0, y: 600.0, width: 152.0, height: 34.0),
        CGRect(x: 28.0, y: 668.0, width: 148.0, height: 26.0),
        CGRect(x: 188.0, y: 668.0, width: 148.0, height: 26.0),
        CGRect(x: 348.0, y: 668.0, width: 152.0, height: 26.0),
        CGRect(x: 48.0, y: 710.0, width: 73.5, height: 16.0),
        CGRect(x: 137.5, y: 710.0, width: 73.0, height: 16.0),
        CGRect(x: 226.5, y: 710.0, width: 67.5, height: 16.0),
        CGRect(x: 310.0, y: 710.0, width: 46.0, height: 16.0),
        CGRect(x: 403.5, y: 710.0, width: 76.5, height: 16.0),
    ]

    /// The send row of the real 528 x 756 window, as the layer measured it (card 212 x 84): hovering
    /// SEND TO AUTO-TUNE put the card on the right half of the button; it must now stay at the pointer, off the button.
    func testAutoTuneCardKeepsOffItsOwnButtonAndTheFooter() {
        let bounds = CGSize(width: 528, height: 756)
        let card = CGSize(width: 212, height: 84)
        let autoTune = CGRect(x: 188, y: 668, width: 148, height: 26)
        let others = Self.windowFrames
        let cursor = CGPoint(x: 220, y: 680)
        let o = HelpTests.origin(cursor: cursor, card: card, in: bounds, control: autoTune, avoiding: others)
        assertCardAtThePointer(o, card: card, bounds: bounds, control: autoTune, pointer: cursor, "send to auto-tune")
    }

    /// A cramped row: the hovered arrow, a counter and a link right beside it, a group around all three.
    func testCardIgnoresAGroupAroundTheControlButAvoidsItsNeighbours() {
        let bounds = CGSize(width: 528, height: 400)
        let card = CGSize(width: 212, height: 60)
        let prev = CGRect(x: 48, y: 200, width: 16, height: 16)
        let counter = CGRect(x: 68, y: 200, width: 40, height: 16)
        let next = CGRect(x: 112, y: 200, width: 16, height: 16)
        let finder = CGRect(x: 140, y: 200, width: 100, height: 16)
        let group = CGRect(x: 48, y: 196, width: 200, height: 24)       // the row around the arrow
        let above = CGRect(x: 48, y: 120, width: 432, height: 60)       // the filename and BPM, readable
        let o = HelpTests.origin(cursor: CGPoint(x: 56, y: 208), card: card, in: bounds, control: prev,
                                        avoiding: [group, prev, counter, next, finder, above])
        let r = CGRect(origin: o, size: card)
        assertCardAtThePointer(o, card: card, bounds: bounds, control: prev, pointer: CGPoint(x: 56, y: 208), "prev arrow")
        for n in [prev, counter, next, finder, above] { XCTAssertFalse(r.intersects(n), "card \(r) covers \(n)") }
    }

    /// No adjacent spot is fully clear: the card still never covers the hovered control and covers the least of the adjacent spots.
    func testCrowdedSurfaceKeepsOffTheHoveredControlAndCoversLeastNearby() {
        let bounds = CGSize(width: 376, height: 300)
        let card = CGSize(width: 212, height: 60)
        var rects: [CGRect] = []
        for y in stride(from: 8.0, to: 290.0, by: 34) { rects.append(CGRect(x: 8, y: y, width: 360, height: 30)) }
        let hovered = rects[4]
        let o = HelpTests.origin(cursor: CGPoint(x: hovered.midX, y: hovered.midY), card: card, in: bounds,
                                        control: hovered, avoiding: rects)
        let r = CGRect(origin: o, size: card)
        assertCardAtThePointer(o, card: card, bounds: bounds, control: hovered,
                               pointer: CGPoint(x: hovered.midX, y: hovered.midY), reach: 40 + hovered.height / 2, "crowded")
        let touched = rects.filter { r.intersects(HelpTipLogic.solid($0)) }.count
        XCTAssertLessThanOrEqual(touched, 2, "a 60 pt card needs at most two 34 pt rows")
    }

    /// The real window, real frames, every tip (forced renders: the control's centre stands in for the
    /// pointer): the card is inside the surface, never over its own control or the pointer, and
    /// right beside the control (nearest edge within ~40 pt of it; a real pointer is somewhere on
    /// the control, so that is what "next to the pointer" can mean for a render). Not up by the
    /// header, across the surface (Sofia, 0.1.82).
    @MainActor
    func testRealWindowCardsStayAtThePointer() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        Pocket.snapshot = true
        var seen: [String: HelpTipLogic.Placement] = [:]
        HelpTipLogic.onPlace = { seen[$0.tip] = $0 }
        defer { Pocket.snapshot = false; HelpTipLogic.onPlace = nil }
        let r = Result(file: URL(fileURLWithPath: "/x/Beats/Beat C.wav"), name: "Beat C.wav", bpm: "142.0",
                       keys: [("Cm", 61), ("Eb", 18), ("Gm", 9)], bpmExact: 141.98, tuningCents: 12,
                       chroma: [1.0, 0.08, 0.42, 0.81, 0.06, 0.37, 0.1, 0.93, 0.62, 0.05, 0.48, 0.12])
        var s = PocketState()
        s.source = "System Audio"
        s.daw = "Pro Tools"
        s.help = true
        s.readout = .result(r, page: "3 OF 3", download: false, options: ResultOptions(
            factor: .one, tuning: Tuning.meter(12, reference: 440), onCycleTempo: {}))
        func face(_ st: PocketState) -> AnyView {
            AnyView(FaceplateFace(state: st, picked: [], url: .constant(""), fieldFocused: .constant(false),
                                  pickFocused: .constant(false)))
        }
        var advanced = s
        advanced.advanced = true
        advanced.harmony = HarmonyPrefs(quality: .seventh, voicing: .root, bars: 2, matchKey: "Am")
        let surfaces: [(String, AnyView)] = [("window", face(s)), ("window+advanced", face(advanced)),
                                             ("pocket", AnyView(PocketView(state: s)))]
        var checked = 0
        for (name, view) in surfaces {
            for tip in HelpText.all {
                seen[tip.id] = nil
                let v = view.environment(\.helpTipForced, tip.id).environment(\.colorScheme, .dark)
                _ = ImageRenderer(content: v).cgImage
                // a tip this surface doesn't draw has no placement
                guard let p = seen[tip.id] else { continue }
                checked += 1
                XCTAssertGreaterThan(p.card.height, 30, "\(name) \(tip.id): the card was never measured")
                let centre = CGPoint(x: p.control.midX, y: p.control.midY)
                assertCardAtThePointer(p.origin, card: p.card, bounds: p.bounds, control: p.control, pointer: centre,
                                       measuredFrom: p.control, "\(name) \(tip.id)")
            }
        }
        XCTAssertGreaterThan(checked, 25, "the real surfaces drew too few tips to prove anything")
    }

    // MARK: which tip is under the pointer (J 2026-11-22: TUNING showed TOP KEYS, the keyboard / scale /
    // Camelot code / FILE / PITCH TO FIT showed nothing)

    func testPointerResolvesToTheInnermostFrame() {
        typealias F = HelpTipLogic.TipFrame
        let group = F(id: "group", rect: CGRect(x: 0, y: 0, width: 200, height: 100))
        let inner = F(id: "inner", rect: CGRect(x: 10, y: 10, width: 40, height: 20))
        let beside = F(id: "beside", rect: CGRect(x: 100, y: 10, width: 40, height: 20))
        let frames = [group, inner, beside]
        XCTAssertEqual(HelpTipLogic.resolve(at: CGPoint(x: 20, y: 20), in: frames), 1, "a chip inside its group wins")
        XCTAssertEqual(HelpTipLogic.resolve(at: CGPoint(x: 110, y: 20), in: frames), 2)
        XCTAssertEqual(HelpTipLogic.resolve(at: CGPoint(x: 70, y: 80), in: frames), 0, "the group where no chip is")
        XCTAssertNil(HelpTipLogic.resolve(at: CGPoint(x: 300, y: 20), in: frames), "off every control: no card")
        XCTAssertNil(HelpTipLogic.resolve(at: CGPoint(x: CGFloat.nan, y: 5), in: frames))
        XCTAssertEqual(HelpTipLogic.resolve(at: CGPoint(x: 20, y: 20), in: [inner, F(id: "twin", rect: inner.rect)]), 1,
                       "equal frames: the later one")
        // a tip further down the window never answers for a pointer on another
        let top = F(id: "top", rect: CGRect(x: 40, y: 290, width: 432, height: 33))
        let tuning = F(id: "tuning", rect: CGRect(x: 40, y: 463, width: 432, height: 12))
        XCTAssertEqual(HelpTipLogic.resolve(at: CGPoint(x: 120, y: 469), in: [top, tuning]), 1)
        // a panel over controls hides what is under it
        let menu = F(id: "menu", rect: CGRect(x: 0, y: 0, width: 60, height: 60), occludes: true)
        XCTAssertNil(HelpTipLogic.resolve(at: CGPoint(x: 20, y: 20), in: [inner, menu]))
        XCTAssertEqual(HelpTipLogic.resolve(at: CGPoint(x: 80, y: 80), in: [group, menu]), 0)
    }

    /// The real surfaces, real frames: the pointer on any control's own frame resolves to that control
    /// (or a part inside it), and no two tips' frames cross (one holds the other, or they are apart).
    @MainActor
    func testEveryTipFrameResolvesToItselfOnTheRealSurfaces() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        Pocket.snapshot = true
        var seen: [String: HelpTipLogic.Placement] = [:]
        HelpTipLogic.onPlace = { seen[$0.tip] = $0 }
        defer { Pocket.snapshot = false; HelpTipLogic.onPlace = nil }
        let r = Result(file: URL(fileURLWithPath: "/x/Beats/Beat C.wav"), name: "Beat C.wav", bpm: "142.0",
                       keys: [("Cm", 61), ("Eb", 18), ("Gm", 9)], bpmExact: 141.98, tuningCents: 12,
                       chroma: [1.0, 0.08, 0.42, 0.81, 0.06, 0.37, 0.1, 0.93, 0.62, 0.05, 0.48, 0.12])
        var s = PocketState()
        s.source = "System Audio"
        s.daw = "Pro Tools"
        s.help = true
        s.readout = .result(r, page: "3 OF 3", download: false, options: ResultOptions(
            factor: .one, tuning: Tuning.meter(12, reference: 440), onCycleTempo: {}))
        var advanced = s
        advanced.advanced = true
        advanced.harmony = HarmonyPrefs(quality: .seventh, voicing: .root, bars: 2, matchKey: "Am")
        func face(_ st: PocketState) -> AnyView {
            AnyView(FaceplateFace(state: st, picked: [], url: .constant(""), fieldFocused: .constant(false),
                                  pickFocused: .constant(false)))
        }
        let surfaces: [(String, AnyView)] = [("window", face(s)), ("window+advanced", face(advanced)),
                                             ("pocket", AnyView(PocketView(state: s)))]
        for (name, view) in surfaces {
            var frames: [HelpTipLogic.TipFrame] = []
            for tip in HelpText.all {
                seen[tip.id] = nil
                _ = ImageRenderer(content: view.environment(\.helpTipForced, tip.id).environment(\.colorScheme, .dark)).cgImage
                if let p = seen[tip.id] { frames.append(HelpTipLogic.TipFrame(id: tip.id, rect: p.control)) }
            }
            XCTAssertGreaterThan(frames.count, 25, "\(name): too few tips drawn to prove anything")
            for (i, f) in frames.enumerated() {
                // the middle and each corner, a little in (a circle's corners are not its own)
                let c = f.rect
                let points = [CGPoint(x: c.midX, y: c.midY), CGPoint(x: c.minX + 3, y: c.midY), CGPoint(x: c.maxX - 3, y: c.midY)]
                for p in points {
                    guard let hit = HelpTipLogic.resolve(at: p, in: frames) else {
                        XCTFail("\(name): the pointer at \(p) on \(f.id) shows no card"); continue
                    }
                    let got = frames[hit]
                    XCTAssertTrue(got.id == f.id || f.rect.insetBy(dx: -0.5, dy: -0.5).contains(got.rect),
                                  "\(name): the pointer at \(p) on \(f.id) shows the \(got.id) card")
                }
                for g in frames[(i + 1)...] {
                    let inter = f.rect.intersection(g.rect)
                    guard !inter.isNull, inter.width > 1, inter.height > 1 else { continue }
                    let nested = f.rect.insetBy(dx: -0.5, dy: -0.5).contains(g.rect) || g.rect.insetBy(dx: -0.5, dy: -0.5).contains(f.rect)
                    XCTAssertTrue(nested, "\(name): \(f.id) \(f.rect) and \(g.id) \(g.rect) cross: one swallows part of the other")
                }
            }
        }
    }

    // MARK: offscreen renders (swift test --filter HelpTests/testRender)

    @MainActor
    func testRenderHelpMode() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        Pocket.snapshot = true
        defer { Pocket.snapshot = false }
        let out = try SnapshotOutput.folder(for: self)
        let r = Result(file: URL(fileURLWithPath: "/x/Beats/Beat A.wav"), name: "Beat A.wav", bpm: "142.0",
                       keys: [("Cm", 64), ("Eb", 18), ("Gm", 9)], bpmExact: 141.98, tuningCents: 12,
                       chroma: [1.0, 0.08, 0.42, 0.81, 0.06, 0.37, 0.1, 0.93, 0.62, 0.05, 0.48, 0.12])
        var s = PocketState()
        s.source = "System Audio"
        s.daw = "Pro Tools"
        s.readout = .result(r, page: nil, download: false, options: ResultOptions(
            factor: .one, tuning: Tuning.meter(12, reference: 440), onCycleTempo: {}))
        var off = s
        off.advanced = true
        off.harmony = HarmonyPrefs(quality: .seventh, voicing: .root, bars: 2, matchKey: "Am")
        var on = off
        on.help = true
        var plainOn = s
        plainOn.help = true

        func write<V: View>(_ v: V, _ name: String) throws {
            let rr = ImageRenderer(content: v.environment(\.colorScheme, .dark))
            rr.scale = 2
            guard let cg = rr.cgImage else { return XCTFail("no image for \(name)") }
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
            try png.write(to: out.appendingPathComponent("\(name).png"))
        }
        func window(_ st: PocketState, forced: HelpTip? = nil) -> some View {
            FaceplateFace(state: st, picked: [], url: .constant(""), fieldFocused: .constant(false),
                          pickFocused: .constant(false))
                .environment(\.helpTipForced, forced?.id)
        }
        try write(window(off), "window-advanced-help-off")
        try write(window(on), "window-advanced-help-on")
        try write(window(on, forced: HelpText.chords), "window-advanced-help-chords")
        var paged = plainOn
        paged.readout = .result(r, page: "3 OF 3", download: false, options: ResultOptions(
            factor: .one, tuning: Tuning.meter(12, reference: 440), onCycleTempo: {}))
        for tip in [HelpText.autoTune, HelpText.prevFile, HelpText.nextFile, HelpText.exportMidi, HelpText.advanced] {
            try write(window(paged, forced: tip), "window-help-" + tip.id.lowercased().replacingOccurrences(of: " ", with: "-"))
        }
        try write(window(plainOn, forced: HelpText.keyboard), "window-default-help-keyboard")
        try write(window(plainOn, forced: HelpText.help), "window-default-help-chip")
        // the forced tip with help off: nothing shows (inert)
        try write(window(off, forced: HelpText.chords), "window-advanced-help-off-forced")
        try write(PocketView(state: plainOn).environment(\.helpTipForced, HelpText.bpm.id),
                  "pocket-help-bpm")
        try write(PocketView(state: plainOn).environment(\.helpTipForced, HelpText.sendDAW.id),
                  "pocket-help-send")
    }
}
