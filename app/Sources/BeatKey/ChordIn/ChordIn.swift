import AppKit

final class ChordIn {
    static let shared = ChordIn()

    private let queue = DispatchQueue(label: "beatkey.chord-in")
    private let paste = ChordPaste()

    func copied(_ chord: ClipChord, change: Int = NSPasteboard.general.changeCount) {
        paste.arm(chord, change: change) { [weak self] chord, pid in self?.pasted(chord, pid: pid) }
    }

    func dropped(_ chord: ClipChord, at point: CGPoint) {
        AppLog.log("chord in (drop): drag session over at \(Int(point.x)),\(Int(point.y))")
        guard let pid = ChordMouse.owner(at: point), let writer = ClipWriters.writer(pid: pid) else { return }
        queue.async {
            guard self.allowed() else { return }
            let app = AXElement.app(pid: pid)
            guard app.role != nil else {
                AppLog.log("ERROR chords: \(writer.daw.name) did not answer Accessibility; nothing written")
                return
            }
            guard writer.editorContains(point, in: app) else {
                writer.settleTrackDrop(in: app, pid: pid)
                return
            }
            self.write(chord, at: point, with: writer, pid: pid, how: "drop")
        }
    }

    private func pasted(_ chord: ClipChord, pid: pid_t) {
        queue.async {
            guard let writer = ClipWriters.writer(pid: pid), writer.editorHasFocus(in: AXElement.app(pid: pid)) else {
                ChordPaste.passOn()
                return
            }
            self.write(chord, at: nil, with: writer, pid: pid, how: "paste")
        }
    }

    private func allowed() -> Bool {
        if SystemPermissions.isGranted(.accessibility) { return true }
        DispatchQueue.main.async { PermissionGuide.shared.need(.accessibility, why: "chords into a clip") }
        return false
    }

    private func write(_ chord: ClipChord, at drop: CGPoint?, with writer: ClipWriter, pid: pid_t, how: String) {
        do {
            do {
                try attempt(chord, at: drop, with: writer, pid: pid)
            } catch let s as SetupNeeded {
                guard DispatchQueue.main.sync(execute: { DAWSendController.confirm(s.title, s.message, button: s.button) }) else {
                    AppLog.log("chord in (\(how)): setup declined for \(writer.daw.name)")
                    return
                }
                activate(pid)
                try s.install?()
                try attempt(chord, at: drop, with: writer, pid: pid)
            }
            AppLog.log("chord in (\(how)): written into \(writer.daw.name)")
        } catch {
            let why = (error as? SetupNeeded)?.message ?? "\(error)"
            AppLog.log("ERROR chords: \(how) failed in \(writer.daw.name): \(why)")
            DispatchQueue.main.async { DAWSendController.alert("\(writer.daw.name) did not take the chord", why) }
        }
    }

    private func attempt(_ chord: ClipChord, at drop: CGPoint?, with writer: ClipWriter, pid: pid_t) throws {
        try writer.prepare(chord, pid: pid)
        activate(pid)
        try ChordMouse.puttingItBack {
            try writer.write(chord, at: drop, app: AXElement.app(pid: pid), pid: pid)
        }
    }

    private func activate(_ pid: pid_t) {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier != pid else { return }
        NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateIgnoringOtherApps])
        Thread.sleep(forTimeInterval: 0.3)
    }
}
