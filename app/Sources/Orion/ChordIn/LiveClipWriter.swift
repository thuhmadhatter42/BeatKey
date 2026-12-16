import AppKit

enum LiveRoll {
    static let editorID = "NoteEditorView"

    static func editor(around node: AXNode?) -> AXNode? {
        var node = node
        while let n = node {
            if n.identifier?.contains(editorID) == true { return n }
            node = n.parent
        }
        return nil
    }

    static func isSilent(_ node: AXNode?) -> Bool {
        guard let node else { return true }
        return ["AXWindow", "AXApplication"].contains(node.role ?? "")
    }

    static func hasFocus(_ app: AXNode) -> Bool {
        let focus = app.focusedElement
        return isSilent(focus) ? menuSaysNotes(app) : editor(around: focus) != nil
    }

    static func menuSaysNotes(_ app: AXNode) -> Bool {
        AXFind.menuItem([["Edit"]], in: app)?.children.flatMap(\.children).contains { $0.title?.contains("Note(s)") == true } ?? false
    }

    static func place(in app: AXNode) -> String? {
        editor(around: app.focusedElement)?.title.flatMap(place(inTitle:))
    }

    static func place(inTitle title: String) -> String? {
        let pattern = #"(-?\d+(?:\.\d+){0,2}\+?)(?: \S+ -?\d+(?:\.\d+){0,2}\+?)?(?:, \(.*\))?$"#
        guard let found = try? NSRegularExpression(pattern: pattern).firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let range = Range(found.range(at: 1), in: title) else { return nil }
        return String(title[range])
    }

    static func couldHoldTheRoll(_ point: CGPoint, window: CGRect) -> Bool {
        window.divided(atDistance: window.height * 0.35, from: .minYEdge).remainder.insetBy(dx: 40, dy: 24).contains(point)
    }

    static func mainWindow(of windows: [CGRect], under point: CGPoint) -> CGRect? {
        guard let front = windows.first(where: { $0.contains(point) }),
              !windows.contains(where: { $0.width * $0.height > front.width * front.height }) else { return nil }
        return front
    }

    static let nudges: [CGFloat] = [0, 13, -13, 26, -26, 39, -39]
}

final class LiveClipWriter: ClipWriter {
    static let shared = LiveClipWriter()
    static let liveTakesDrop: TimeInterval = 0.6
    let daw = DAW.ableton

    func editorContains(_ point: CGPoint, in app: AXNode) -> Bool {
        let hit = app.element(at: point)
        guard LiveRoll.isSilent(hit) else { return LiveRoll.editor(around: hit)?.frame?.contains(point) == true }
        guard let pid = app.pid, let window = LiveRoll.mainWindow(of: app.windows.compactMap(\.frame), under: point),
              LiveRoll.couldHoldTheRoll(point, window: window) else { return false }
        Thread.sleep(forTimeInterval: LiveClipWriter.liveTakesDrop)
        guard let view = try? LiveScript.of(pid: pid).view() else { return true }
        return view.clipOpen && view.quietFor > LiveClipWriter.liveTakesDrop * 1.5
    }

    func editorHasFocus(in app: AXNode) -> Bool { LiveRoll.hasFocus(app) }

    func settleTrackDrop(in app: AXNode, pid: pid_t) {}

    func write(_ chord: ClipChord, at drop: CGPoint?, app: AXNode, pid: pid_t) throws {
        let script = try LiveScript.of(pid: pid)
        if let drop { try click(drop, app: app, script: script) }
        guard try script.put(chord, at: LiveRoll.place(in: app), exactly: drop != nil) == .staged else { return }
        ChordPaste.press(ChordPaste.cKey)
        Thread.sleep(forTimeInterval: 0.12)
        try script.unstage()
        ChordPaste.press(ChordPaste.vKey)
        Thread.sleep(forTimeInterval: 0.25)
        try script.landed()
        guard try script.view().selected > 0 else {
            throw DAWError("Live did not paste the chord. Click the clip's notes, then try again.")
        }
    }

    private func click(_ drop: CGPoint, app: AXNode, script: LiveScript) throws {
        let view = try script.view()
        guard view.clipOpen else { throw DAWError(view.why) }
        if view.drawing { try script.draw(false) }
        defer { if view.drawing { try? script.draw(true) } }
        let frame = LiveRoll.editor(around: app.element(at: drop))?.frame
        for nudge in LiveRoll.nudges {
            let spot = CGPoint(x: drop.x, y: drop.y + nudge)
            if let frame, !frame.contains(spot) { continue }
            ChordMouse.click(spot)
            guard LiveRoll.hasFocus(app) else { throw DAWError("Drop the chord on the notes of an open MIDI clip.") }
            if try script.view().selected == 0 { return }
        }
        throw DAWError("There are notes all around that spot. Drop the chord on an empty part of the clip.")
    }
}
