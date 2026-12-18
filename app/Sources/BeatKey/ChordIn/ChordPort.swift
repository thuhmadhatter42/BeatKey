import AppKit

enum ChordPort {
    static let hold: TimeInterval = 0.15
    static let newPortSettles: TimeInterval = 1.5

    static func play(_ notes: [Int]) throws {
        let (wasReady, ready) = DispatchQueue.main.sync { (MidiOut.shared.ready, MidiOut.shared.start()) }
        guard ready else { throw DAWError("Beat Key's MIDI port could not start.") }
        if !wasReady { Thread.sleep(forTimeInterval: newPortSettles) }
        MidiOut.shared.send(notes.map { .on($0) })
        Thread.sleep(forTimeInterval: hold)
        MidiOut.shared.send(notes.map { .off($0) })
        Thread.sleep(forTimeInterval: hold)
    }
}

enum ChordMouse {
    static func click(_ point: CGPoint, flags: CGEventFlags = []) {
        let source = CGEventSource(stateID: .hidSystemState)
        for type in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
            guard let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left) else { continue }
            e.flags = flags
            e.setIntegerValueField(.mouseEventClickState, value: 1)
            e.post(tap: .cghidEventTap)
            Thread.sleep(forTimeInterval: 0.05)
        }
        Thread.sleep(forTimeInterval: 0.2)
    }

    static func puttingItBack<T>(_ body: () throws -> T) rethrows -> T {
        let home = CGEvent(source: nil)?.location
        defer { if let home { CGWarpMouseCursorPosition(home) } }
        return try body()
    }

    static func owner(at point: CGPoint) -> pid_t? {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return windows.first { w in
            guard let layer = w[kCGWindowLayer as String] as? Int, (0..<20).contains(layer),
                  let box = w[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: box) else { return false }
            return frame.contains(point)
        }?[kCGWindowOwnerPID as String] as? pid_t
    }
}
