import AppKit

struct ToolSwitch {
    let held: String
    let selector: String
    let from: String
    let set: (String) throws -> Void

    func holding(_ body: () throws -> Void) throws {
        guard held != selector else { return try body() }
        defer {
            do { try set(held) } catch { AppLog.log("chord in: ERROR Pro Tools tool \(held) not put back: \(error)") }
        }
        try set(selector)
        try body()
    }
}

enum ProToolsEditor {
    static func window(under point: CGPoint, in app: AXNode) -> AXNode? {
        guard let front = app.windows.first(where: { $0.frame?.contains(point) == true }),
              front.title?.lowercased().contains("midi editor") == true else { return nil }
        return front
    }

    static func undo(in app: AXNode) -> AXNode? {
        AXFind.menuItem([["Edit"]], in: app)?.children.flatMap(\.children).first { $0.title?.contains("Undo") == true }
    }

    static func tools(in window: AXNode) -> [(name: String, node: AXNode)] {
        AXFind.all(.role("AXButton", "AXRadioButton", "AXPopUpButton"), in: window).compactMap { b in
            [b.title, b.desc].compactMap { $0 }.first { $0.lowercased().contains("tool") }.map { ($0, b) }
        }
    }

    static func isLit(_ node: AXNode) -> Bool { ["1", "selected", "on"].contains(node.valueText?.lowercased() ?? "") }

    static func ownTool(in window: AXNode) -> ToolSwitch? {
        let tools = tools(in: window)
        let lit = tools.filter { isLit($0.node) }
        guard let selector = tools.first(where: { $0.name.lowercased().hasPrefix("selector") }),
              let held = lit.first(where: { $0.name.lowercased().contains("smart") }) ?? lit.first else { return nil }
        return ToolSwitch(held: held.name, selector: selector.name, from: "its window") { name in
            guard tools.first(where: { $0.name == name })?.node.perform(kAXPressAction) == true else {
                throw DAWError("Pro Tools' \(name) could not be pressed.")
            }
        }
    }

    static func kind(_ title: String?) -> String {
        guard let title, !title.isEmpty else { return "-" }
        return title.contains(":") ? String(title.prefix { $0 != ":" }) : title.lowercased().contains("midi editor") ? "MIDI Editor" : "other"
    }

    static func describe(_ app: AXNode, at point: CGPoint) -> String {
        let windows = app.windows.map { "\"\(kind($0.title))\" \($0.subrole ?? "-") \($0.frame.map { NSStringFromRect($0) } ?? "-")" }
        var chain: [String] = [], node = app.element(at: point)
        while let n = node, chain.count < 12 {
            chain.append([n.role, n.identifier].map { $0 ?? "-" }.joined(separator: "/"))
            node = n.parent
        }
        return "point \(Int(point.x)),\(Int(point.y)); windows front first: \(windows.joined(separator: ", ")); under the mouse: \(chain.isEmpty ? "nothing" : chain.joined(separator: " < "))"
    }

    static func describeTools(_ window: AXNode) -> String {
        let found = tools(in: window).map { "\($0.name)=\($0.node.valueText ?? "-")" }
        return found.isEmpty ? "none" : found.joined(separator: ", ")
    }
}

final class ProToolsClipWriter: ClipWriter {
    static let shared = ProToolsClipWriter()
    let daw = DAW.proTools

    var pause: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    var click: (CGPoint) -> Void = { ChordMouse.click($0) }
    var pasteKey: () -> Void = { ChordPaste.passOn() }
    var ptslTool: () throws -> ToolSwitch = { try ProToolsDriver().editTool().selector() }
    var insertion: () -> String = { (try? ProToolsDriver().editInsertion()) ?? "unknown" }
    var isFront: (pid_t) -> Bool = { NSWorkspace.shared.frontmostApplication?.processIdentifier == $0 }

    func editorContains(_ point: CGPoint, in app: AXNode) -> Bool {
        let before = (undo: undoTitle(app), windows: app.windows.count)
        log("drop: \(ProToolsEditor.describe(app, at: point))")
        guard ProToolsEditor.window(under: point, in: app) != nil else {
            log("drop: not a MIDI Editor window, left to Pro Tools")
            return false
        }
        pause(0.8)
        let after = (undo: undoTitle(app), windows: app.windows.count)
        guard after == before else {
            log("drop: Pro Tools took the file itself (\(before) then \(after)), nothing pasted")
            return false
        }
        return true
    }

    func editorHasFocus(in app: AXNode) -> Bool { true }

    func takesPaste(copiedInIt: Bool) -> Bool { copiedInIt }

    func copies(key: Int64, flags: CGEventFlags, mark: Int64) -> Bool {
        ChordPaste.isCopy(key: key, flags: flags, mark: mark, holding: ChordPaste.anyCopyHolds)
    }

    func settleTrackDrop(in app: AXNode, pid: pid_t) {}

    func prepare(_ chord: ClipChord, pid: pid_t) throws {
        guard ChordClip.put(chord) else { throw DAWError("The chord could not be put on the clipboard.") }
        guard isFront(pid) else { return }
        DispatchQueue.main.sync { NSApp.activate(ignoringOtherApps: true) }
        for _ in 0..<20 where isFront(pid) { pause(0.05) }
        log("stepped away from Pro Tools so it reads the clipboard: \(isFront(pid) ? "NO, it stayed in front" : "yes")")
    }

    func write(_ chord: ClipChord, at drop: CGPoint?, app: AXNode, pid: pid_t) throws {
        guard isFront(pid) else { throw DAWError("Pro Tools did not come to the front.") }
        guard let drop else {
            log("paste: Pro Tools stepped away and back, so it reads the new clipboard")
            return try paste(in: app, after: undoTitle(app))
        }
        guard let window = ProToolsEditor.window(under: drop, in: app) else {
            throw DAWError("Drop the chord on Pro Tools' MIDI Editor.")
        }
        log("tools in the MIDI Editor: \(ProToolsEditor.describeTools(window))")
        let tool = try ProToolsEditor.ownTool(in: window) ?? ptslTool()
        log("tool \(tool.held) to \(tool.selector) by \(tool.from); insertion \(insertion())")
        try tool.holding {
            pause(0.2)
            let before = undoTitle(app)
            click(drop)
            pause(0.2)
            let clicked = undoTitle(app)
            log("clicked: undo \"\(before ?? "-")\" then \"\(clicked ?? "-")\"; insertion \(insertion())")
            guard clicked == before else {
                let undone = ProToolsEditor.undo(in: app)?.perform(kAXPressAction) == true
                log("the click edited the clip; undone: \(undone)")
                throw DAWError("Pro Tools' Edit tool changed the clip. Pick the Selector in the MIDI Editor, then drop the chord again.")
            }
            guard isFront(pid) else { throw DAWError("Pro Tools did not stay in front.") }
            try paste(in: app, after: clicked)
        }
    }

    private func paste(in app: AXNode, after before: String?) throws {
        pasteKey()
        pause(0.6)
        let pasted = undoTitle(app)
        log("pasted: undo \"\(pasted ?? "-")\"; insertion \(insertion())")
        if let pasted, pasted == before, !pasted.contains("Paste") { throw DAWError("Pro Tools did not paste the chord.") }
    }

    private func undoTitle(_ app: AXNode) -> String? { ProToolsEditor.undo(in: app)?.title }

    private func log(_ line: String) { AppLog.log("chord in (Pro Tools): \(line)") }
}
