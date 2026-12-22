import AppKit

enum ChordDragGeometry {
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func globalPoint(fromScreen p: CGPoint, primaryHeight h: CGFloat) -> CGPoint {
        CGPoint(x: p.x, y: h - p.y)
    }

    static func globalRect(fromScreen r: CGRect, primaryHeight h: CGFloat) -> CGRect {
        CGRect(x: r.minX, y: h - r.maxY, width: r.width, height: r.height)
    }
}

enum DragEnd: Equatable {
    case cancelled, ownCell, elsewhere

    static func decide(at point: CGPoint, from source: CGRect?, escaped: Bool) -> DragEnd {
        if escaped { return .cancelled }
        if source?.contains(point) == true { return .ownCell }
        return .elsewhere
    }
}
