import AppKit
import QuartzCore
import SwiftUI

enum ListenArc {
    static let trim: CGFloat = 0.18
    static let lineWidth: CGFloat = 5
    static let inset: CGFloat = 12
    static let turn: CFTimeInterval = 1.6
}

struct ListenArcView: View {
    @Environment(\.palette) private var palette
    @Environment(\.highContrast) private var highContrast
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let color: Color

    var body: some View {
        if Pocket.snapshot {
            ListenArcView.still(color, palette)
        } else {
            ListenArcLayer(color: NSColor(color), glow: highContrast || palette.highContrast ? nil : HouseGlow.scaled(HouseGlow.Full.litChip[0]),
                           spinning: !reduceMotion)
        }
    }

    static func still(_ color: Color, _ palette: Palette) -> some View {
        Circle().trim(from: 0, to: ListenArc.trim)
            .stroke(color, style: StrokeStyle(lineWidth: ListenArc.lineWidth, lineCap: .round))
            .rotationEffect(.degrees(-90))
            .padding(ListenArc.inset)
            .paletteGlow(HouseGlow.Full.litChip, palette, color: color)
    }
}

struct ListenArcLayer: NSViewRepresentable {
    let color: NSColor
    let glow: HouseGlow.Layer?
    let spinning: Bool

    func makeNSView(context: Context) -> ArcView { ArcView() }

    func updateNSView(_ v: ArcView, context: Context) {
        v.set(color: color, glow: glow, spinning: spinning)
    }

    final class ArcView: CompositorView {
        let arc = CAShapeLayer()
        private var spinning = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            arc.fillColor = nil
            arc.lineWidth = ListenArc.lineWidth
            arc.lineCap = .round
            arc.strokeEnd = ListenArc.trim
            arc.shadowOffset = .zero
            root.addSublayer(arc)
        }

        required init?(coder: NSCoder) { nil }

        func set(color: NSColor, glow: HouseGlow.Layer?, spinning: Bool) {
            quietly {
                arc.strokeColor = color.cgColor
                arc.shadowColor = color.cgColor
                arc.shadowOpacity = Float(glow?.opacity ?? 0)
                arc.shadowRadius = glow?.radius ?? 0
            }
            guard spinning != self.spinning else { return }
            self.spinning = spinning
            run()
        }

        override func place() {
            let b = bounds
            let r = (min(b.width, b.height) - ListenArc.inset * 2) / 2
            let path = CGMutablePath()
            path.addArc(center: CGPoint(x: b.midX, y: b.midY), radius: max(r, 0), startAngle: 0, endAngle: -2 * .pi, clockwise: true)
            quietly {
                arc.bounds = b
                arc.position = CGPoint(x: b.midX, y: b.midY)
                arc.path = path
                arc.setAffineTransform(CGAffineTransform(rotationAngle: .pi / 2))
            }
            run()
        }

        private func run() {
            arc.removeAnimation(forKey: "spin")
            guard spinning else { return }
            let a = CABasicAnimation(keyPath: "transform.rotation.z")
            a.fromValue = CGFloat.pi / 2
            a.toValue = CGFloat.pi / 2 - 2 * .pi
            a.duration = ListenArc.turn
            a.repeatCount = .infinity
            a.timingFunction = CAMediaTimingFunction(name: .linear)
            a.isRemovedOnCompletion = false
            arc.add(a, forKey: "spin")
        }
    }
}

enum Sweep {
    static let height: CGFloat = 3
    static let radius: CGFloat = 2
    static let share: CGFloat = 0.4
    static let travel: CGFloat = 2.6
    static let duration: CFTimeInterval = 1.4
    static let curve = (0.4, 0.0, 0.2, 1.0)
}

struct RunningBar: View {
    @Environment(\.palette) private var palette
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if Pocket.snapshot {
                palette.a4.clipShape(RoundedRectangle(cornerRadius: Sweep.radius))
            } else {
                SweepLayer(track: NSColor(palette.a4), bar: NSColor(palette.a1), moving: !reduceMotion)
            }
        }
        .frame(height: Sweep.height)
    }
}

struct SweepLayer: NSViewRepresentable {
    let track: NSColor
    let bar: NSColor
    let moving: Bool

    func makeNSView(context: Context) -> BarView { BarView() }

    func updateNSView(_ v: BarView, context: Context) {
        v.set(track: track, bar: bar, moving: moving)
    }

    final class BarView: CompositorView {
        let bar = CALayer()
        private var moving = false

        override init(frame: NSRect) {
            super.init(frame: frame)
            root.masksToBounds = true
            bar.anchorPoint = CGPoint(x: 0, y: 0.5)
            root.addSublayer(bar)
        }

        required init?(coder: NSCoder) { nil }

        func set(track: NSColor, bar color: NSColor, moving: Bool) {
            quietly {
                root.backgroundColor = track.cgColor
                bar.backgroundColor = color.cgColor
            }
            guard moving != self.moving else { return }
            self.moving = moving
            place()
        }

        override func place() {
            let b = bounds
            let w = b.width * Sweep.share
            quietly {
                root.cornerRadius = min(Sweep.radius, b.height / 2)
                bar.bounds = CGRect(x: 0, y: 0, width: w, height: b.height)
                bar.position = CGPoint(x: moving ? -w : 0, y: b.midY)
            }
            bar.removeAnimation(forKey: "sweep")
            guard moving, w > 0 else { return }
            let a = CABasicAnimation(keyPath: "position.x")
            a.fromValue = -w
            a.toValue = w * Sweep.travel
            a.duration = Sweep.duration
            a.repeatCount = .infinity
            let c = Sweep.curve
            a.timingFunction = CAMediaTimingFunction(controlPoints: Float(c.0), Float(c.1), Float(c.2), Float(c.3))
            a.isRemovedOnCompletion = false
            bar.add(a, forKey: "sweep")
        }
    }
}

class CompositorView: NSView {
    let root = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    required init?(coder: NSCoder) { nil }

    override func makeBackingLayer() -> CALayer { root }
    override var isFlipped: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        place()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let s = window?.backingScaleFactor ?? 2
        quietly { scale(root, s) }
        place()
    }

    private func scale(_ l: CALayer, _ s: CGFloat) {
        l.contentsScale = s
        l.sublayers?.forEach { scale($0, s) }
    }

    func place() {}

    func quietly(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }
}

struct LiveMeter: NSViewRepresentable {
    let level: LiveLevel
    let listening: Bool
    let colors: [NSColor]
    let unlit: Double

    static func size(gap: CGFloat) -> CGSize {
        CGSize(width: CGFloat(SourceField.segments) * MeterLook.width + CGFloat(SourceField.segments - 1) * gap, height: MeterLook.height)
    }

    let gap: CGFloat

    func makeNSView(context: Context) -> MeterView { MeterView(level: level) }

    func updateNSView(_ v: MeterView, context: Context) {
        v.set(colors: colors, unlit: unlit, gap: gap, listening: listening)
    }

    final class MeterView: CompositorView {
        let level: LiveLevel
        private(set) var segments: [CALayer] = []
        private var colors: [NSColor] = []
        private var unlit: Double = 0.12
        private var gap: CGFloat = 1
        private var listening = false
        private(set) var lit = -1
        private var watching = false
        private var observers: [NSObjectProtocol] = []

        init(level: LiveLevel) {
            self.level = level
            super.init(frame: .zero)
            segments = (0..<SourceField.segments).map { _ in
                let l = CALayer()
                l.cornerRadius = MeterLook.radius
                root.addSublayer(l)
                return l
            }
        }

        required init?(coder: NSCoder) { nil }

        deinit {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            if watching { level.unwatch(ObjectIdentifier(self)) }
        }

        func set(colors: [NSColor], unlit: Double, gap: CGFloat, listening: Bool) {
            self.colors = colors
            self.unlit = unlit
            self.gap = gap
            self.listening = listening
            lit = -1
            place()
            follow()
        }

        override func place() {
            quietly {
                let s = root.contentsScale, full = bounds.height
                func snap(_ v: CGFloat) -> CGFloat { (v * s).rounded(.toNearestOrAwayFromZero) / s }
                for (i, l) in segments.enumerated() {
                    let h = MeterLook.height(i)
                    let top = full - MeterLook.y(i) - h
                    let y0 = snap(top), y1 = snap(top + h)
                    l.frame = CGRect(x: CGFloat(i) * (MeterLook.width + gap), y: full - y1, width: MeterLook.width, height: y1 - y0)
                }
            }
            draw(level.value)
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers = []
            if let w = window {
                for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
                    observers.append(NotificationCenter.default.addObserver(forName: name, object: w, queue: .main) { [weak self] _ in self?.follow() })
                }
            }
            follow()
        }

        var shown: Bool {
            guard let w = window else { return false }
            return listening && w.occlusionState.contains(.visible) && !w.isMiniaturized
        }

        private func follow() {
            let want = shown
            guard want != watching else { return }
            watching = want
            if want { level.watch(ObjectIdentifier(self)) { [weak self] v in self?.draw(v) } }
            else { level.unwatch(ObjectIdentifier(self)); draw(0) }
        }

        func draw(_ v: Float) {
            let n = LevelMeter.lit(listening ? v : 0, count: SourceField.segments)
            guard n != lit, colors.count == segments.count else { return }
            lit = n
            quietly {
                for (i, l) in segments.enumerated() {
                    l.backgroundColor = colors[i].withAlphaComponent(i < n ? colors[i].alphaComponent : colors[i].alphaComponent * CGFloat(unlit)).cgColor
                }
            }
        }
    }
}
