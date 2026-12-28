import AppKit

struct ClipChord: Equatable {
    let notes: [Int]
    let bars: Int
}

extension ChordClip {
    static func put(_ chord: ClipChord, on board: NSPasteboard = .general) -> Bool {
        let bytes = MidiExport.data(bpm: nil, key: nil, trackName: "Beat Key", notes: chord.notes, noteTicks: ticks(bars: chord.bars), velocity: velocity)
        board.clearContents()
        return board.setData(bytes, forType: pasteboardMidiType)
    }
}

protocol ClipWriter {
    var daw: DAW { get }
    func editorContains(_ point: CGPoint, in app: AXNode) -> Bool
    func editorHasFocus(in app: AXNode) -> Bool
    func takesPaste(copiedInIt: Bool) -> Bool
    func copies(key: Int64, flags: CGEventFlags, mark: Int64) -> Bool
    func prepare(_ chord: ClipChord, pid: pid_t) throws
    func settleTrackDrop(in app: AXNode, pid: pid_t)
    func write(_ chord: ClipChord, at drop: CGPoint?, app: AXNode, pid: pid_t) throws
}

extension ClipWriter {
    func takesPaste(copiedInIt: Bool) -> Bool { true }
    func copies(key: Int64, flags: CGEventFlags, mark: Int64) -> Bool { ChordPaste.isCopy(key: key, flags: flags, mark: mark) }
    func prepare(_ chord: ClipChord, pid: pid_t) throws {}
}

enum ClipWriters {
    static let all: [ClipWriter] = [
        LogicClipWriter.shared,
        LiveClipWriter.shared,
        ProToolsClipWriter.shared,
    ]

    static func writer(pid: pid_t?) -> ClipWriter? {
        guard let pid, let app = NSRunningApplication(processIdentifier: pid),
              let daw = DAW.from(bundleID: app.bundleIdentifier, name: app.localizedName) else { return nil }
        return all.first { $0.daw == daw }
    }
}
