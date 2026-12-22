import AppKit
import Carbon.HIToolbox
import SwiftUI

struct ChordDragSource: NSViewRepresentable {
    let file: () -> URL?
    let ended: (DragEnd) -> Void
    let tap: () -> Void

    func makeNSView(context: Context) -> ChordDragView {
        let view = ChordDragView()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: ChordDragView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: ChordDragView) {
        view.file = file
        view.ended = ended
        view.tap = tap
    }
}

final class ChordDragView: NSView, NSDraggingSource {
    var file: () -> URL? = { nil }
    var ended: (DragEnd) -> Void = { _ in }
    var tap: () -> Void = {}
    private var mouseDownAt: NSPoint?
    private var dragging = false

    override func isAccessibilityElement() -> Bool { false }

    override func mouseDown(with event: NSEvent) {
        mouseDownAt = event.locationInWindow
        dragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard !dragging, let start = mouseDownAt else { return }
        let moved = hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y)
        guard moved > 3 else { return }
        dragging = true
        guard let url = file() else {
            NSSound.beep()
            return
        }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        item.setDraggingFrame(bounds, contents: preview())
        beginDraggingSession(with: [item], event: event, source: self)
    }

    private func preview() -> NSImage? {
        guard let root = window?.contentView else { return nil }
        let area = convert(bounds, to: root)
        guard let rep = root.bitmapImageRepForCachingDisplay(in: area) else { return nil }
        root.cacheDisplay(in: area, to: rep)
        let image = NSImage(size: bounds.size)
        image.addRepresentation(rep)
        return image
    }

    override func mouseUp(with event: NSEvent) {
        if !dragging { tap() }
        mouseDownAt = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        .copy
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let height = ChordDragGeometry.primaryHeight
        ended(DragEnd.decide(at: ChordDragGeometry.globalPoint(fromScreen: screenPoint, primaryHeight: height),
                             from: window.map { ChordDragGeometry.globalRect(fromScreen: $0.frame, primaryHeight: height) },
                             escaped: escapePressed()))
    }

    private func escapePressed() -> Bool {
        guard let e = NSApp.currentEvent else { return false }
        return e.type == .keyDown && Int(e.keyCode) == kVK_Escape
    }
}
