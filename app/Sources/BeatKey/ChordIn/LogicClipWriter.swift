import AppKit

enum LogicRoll {
    static let name = "Piano Roll"

    static func groups(in app: AXNode) -> [AXNode] {
        app.windows.compactMap { AXFind.first(AXMatch(roles: ["AXGroup"], labels: [name]), in: $0) }
    }

    static func midiIn(in roll: AXNode) -> AXNode? {
        AXFind.all(.role("AXCheckBox"), in: roll).first { $0.desc?.hasPrefix("MIDI In") == true }
    }

    static func wholeNoteButton(in window: AXNode) -> AXNode? {
        AXFind.all(.role("AXButton"), in: window).first { $0.help?.hasPrefix("Insert 1/1 notes") == true }
    }

    static func tempoRefusal(in app: AXNode) -> AXNode? {
        for w in app.windows {
            let asks = AXFind.all(.role("AXStaticText"), in: w).contains { $0.valueText?.hasPrefix("Also import tempo information") == true }
            if asks { return AXFind.first(AXMatch(roles: ["AXButton"], labels: ["No"]), in: w) }
        }
        return nil
    }

    static func hasFocus(_ app: AXNode) -> Bool {
        var node = app.focusedElement
        while let n = node {
            if n.desc == name { return true }
            node = n.parent
        }
        return false
    }

    static func playheads(in app: AXNode) -> [CGRect] {
        app.windows.flatMap { AXFind.all(AXMatch(roles: ["AXValueIndicator"], labels: ["Playhead thumb"]), in: $0) }
            .compactMap(\.frame)
    }

    static func emptySpot(at drop: CGPoint, in roll: AXNode) -> CGPoint? {
        guard let area = AXFind.first(AXMatch(roles: ["AXLayoutArea"], labels: [name]), in: roll),
              let top = AXFind.first(AXMatch(labels: ["Piano Roll time ruler"]), in: roll)?.frame?.maxY,
              let bottom = roll.frame?.maxY, let left = area.frame?.minX,
              drop.x >= left, drop.y > top, drop.y < bottom else { return nil }
        let notes = area.children.compactMap(\.frame).filter { $0.height < 60 && $0.minX - 4 <= drop.x && drop.x <= $0.maxX + 4 }
        let heights = [drop.y] + stride(from: top + 12, to: bottom - 24, by: 9)
        return heights.first { y in !notes.contains { $0.minY - 2 <= y && y <= $0.maxY + 2 } }.map { CGPoint(x: drop.x, y: $0) }
    }

    static func focusPoint(in roll: AXNode, beside control: AXNode) -> CGPoint? {
        guard let c = control.frame,
              let bar = roll.children.first(where: { $0.frame.map { $0.contains(c) && $0.height < 60 } ?? false }),
              let f = bar.frame else { return nil }
        let controls = AXFind.all(AXMatch(), in: bar).filter { !["AXGroup", "AXToolbar"].contains($0.role ?? "") }
        return widestGap(in: f.minX...f.maxX, around: controls.compactMap(\.frame)).map { CGPoint(x: $0, y: f.midY) }
    }

    static func widestGap(in span: ClosedRange<CGFloat>, around frames: [CGRect]) -> CGFloat? {
        var edge = span.lowerBound
        var best: (width: CGFloat, middle: CGFloat) = (0, 0)
        for f in frames.sorted(by: { $0.minX < $1.minX }) + [CGRect(x: span.upperBound, y: 0, width: 0, height: 0)] {
            let width = f.minX - edge
            if width > best.width { best = (width, edge + width / 2) }
            edge = max(edge, f.maxX)
        }
        return best.width >= 12 ? best.middle : nil
    }
}

final class LogicClipWriter: ClipWriter {
    static let shared = LogicClipWriter()
    let daw = DAW.logic
    private var wholeNotesSetFor: pid_t?

    func editorContains(_ point: CGPoint, in app: AXNode) -> Bool {
        LogicRoll.groups(in: app).contains { $0.frame?.contains(point) == true }
    }

    func editorHasFocus(in app: AXNode) -> Bool { LogicRoll.hasFocus(app) }

    func settleTrackDrop(in app: AXNode, pid: pid_t) {
        let runner = AXRunner(app: app, pid: pid)
        if let no = runner.wait({ LogicRoll.tempoRefusal(in: app) }) { no.perform(kAXPressAction) }
    }

    func write(_ chord: ClipChord, at drop: CGPoint?, app: AXNode, pid: pid_t) throws {
        let runner = AXRunner(app: app, pid: pid)
        guard let roll = LogicRoll.groups(in: app).first else { throw DAWError("Open your clip in Logic's Piano Roll, then try again.") }
        guard let midiIn = LogicRoll.midiIn(in: roll) else { throw simplifiedMode(app: app, pid: pid) }
        try setWholeNotes(runner)
        if let spot = drop.flatMap({ LogicRoll.emptySpot(at: $0, in: roll) }) {
            ChordMouse.click(spot, flags: .maskShift)
        } else if let bar = LogicRoll.focusPoint(in: roll, beside: midiIn) {
            ChordMouse.click(bar)
        } else {
            throw DAWError("Make Logic's Piano Roll wider, then try again.")
        }
        let before = LogicRoll.playheads(in: app)
        let wasOn = midiIn.valueText == "1"
        if !wasOn { midiIn.perform(kAXPressAction) }
        defer { if !wasOn { midiIn.perform(kAXPressAction) } }
        guard runner.wait({ midiIn.valueText == "1" ? true : nil }) != nil else { throw DAWError("Logic did not turn on MIDI In.") }
        Thread.sleep(forTimeInterval: 0.1)
        for _ in 0..<max(1, chord.bars) { try ChordPort.play(chord.notes) }
        guard runner.wait({ LogicRoll.playheads(in: app) != before ? true : nil }) != nil else {
            throw DAWError("Logic's playhead is outside the clip. Drag the chord onto the spot you want, or move the playhead there and paste.")
        }
    }

    private func setWholeNotes(_ runner: AXRunner) throws {
        guard wholeNotesSetFor != runner.pid else { return }
        let find = { runner.app.windows.first { $0.title?.contains("Step Input Keyboard") == true } }
        let wasOpen = find() != nil
        if !wasOpen { try runner.step(.menu([["Window"], ["Step Input Keyboard"]])) }
        guard let window = runner.wait(find), let button = runner.wait({ LogicRoll.wholeNoteButton(in: window) }),
              button.perform(kAXPressAction) else { throw DAWError("Logic's note length could not be set to one bar.") }
        if !wasOpen { close(window) }
        wholeNotesSetFor = runner.pid
    }

    private func close(_ window: AXNode) {
        window.children.first { $0.subrole == kAXCloseButtonSubrole }?.perform(kAXPressAction)
    }

    private func simplifiedMode(app: AXNode, pid: pid_t) -> SetupNeeded {
        SetupNeeded(title: "Let Beat Key write chords in Logic?",
                    message: "Logic is in Simplified Mode, which hides chord input. Beat Key can turn on Logic's Complete Features. You only do this once.",
                    button: "Turn On",
                    install: {
            let runner = AXRunner(app: app, pid: pid)
            let box = AXMatch(roles: ["AXCheckBox"], labels: ["Enable Complete Features"])
            try runner.step(.menu([["Logic Pro"], ["Settings", "Settings…"], ["Advanced", "Advanced…"]]))
            guard let window = runner.wait({ app.windows.first { AXFind.first(box, in: $0) != nil } }),
                  let check = AXFind.first(box, in: window) else {
                throw DAWError("Turn on Logic › Settings › Advanced › Enable Complete Features, then try again.")
            }
            if check.valueText != "1" { check.perform(kAXPressAction) }
            Thread.sleep(forTimeInterval: 1)
            self.close(window)
        })
    }
}
