import AppKit
import QuartzCore
import SwiftUI
import XCTest
@testable import BeatKey

@MainActor
final class CompositorLookTests: XCTestCase {
    struct Diff: CustomStringConvertible {
        let mean: Double
        let max: Int
        let over8: Int
        let pixels: Int
        var description: String { String(format: "mean %.3f/255, max %d/255, %d of %d pixels differ by more than 8", mean, max, over8, pixels) }
    }

    static let scale: CGFloat = 2

    static func bitmap(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    static func swiftUI<V: View>(_ v: V, _ size: CGSize) throws -> CGImage {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        let r = ImageRenderer(content: v.frame(width: size.width, height: size.height).environment(\.colorScheme, .dark))
        r.scale = scale
        let img = try XCTUnwrap(r.cgImage)
        let ctx = bitmap(Int(size.width * scale), Int(size.height * scale))
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: ctx.width, height: ctx.height))
        return ctx.makeImage()!
    }

    static func layer(_ view: CompositorView, _ size: CGSize) -> CGImage {
        func scaleAll(_ l: CALayer) { l.contentsScale = scale; l.sublayers?.forEach(scaleAll) }
        scaleAll(view.root)
        if view.frame.size != size { view.frame = CGRect(origin: .zero, size: size) }
        let ctx = bitmap(Int(size.width * scale), Int(size.height * scale))
        ctx.scaleBy(x: scale, y: scale)
        view.root.render(in: ctx)
        return ctx.makeImage()!
    }

    static func diff(_ a: CGImage, _ b: CGImage) -> Diff {
        func bytes(_ i: CGImage) -> [UInt8] {
            let ctx = bitmap(i.width, i.height)
            ctx.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height))
            let p = ctx.data!.assumingMemoryBound(to: UInt8.self)
            return Array(UnsafeBufferPointer(start: p, count: i.width * i.height * 4))
        }
        let x = bytes(a), y = bytes(b)
        var sum = 0, mx = 0, over = 0
        for i in stride(from: 0, to: x.count, by: 4) {
            var px = 0
            for c in 0..<4 { let d = abs(Int(x[i + c]) - Int(y[i + c])); sum += d; px = Swift.max(px, d) }
            mx = Swift.max(mx, px)
            if px > 8 { over += 1 }
        }
        return Diff(mean: Double(sum) / Double(x.count), max: mx, over8: over, pixels: x.count / 4)
    }

    static func write(_ img: CGImage, _ name: String, _ dir: URL) throws {
        let k = max(1, Int((64.0 / Double(min(img.width, img.height))).rounded(.up)))
        let ctx = bitmap(img.width * k, img.height * k)
        ctx.interpolationQuality = .none
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width * k, height: img.height * k))
        let shown = try XCTUnwrap(ctx.makeImage())
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: shown).representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent(name))
    }

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    override func tearDown() {
        Pocket.snapshot = false
        super.tearDown()
    }

    func testListenArcLooksTheSameOnTheCompositor() throws {
        let out = try SnapshotOutput.folder(for: self)
        let side = Dial.side
        let size = CGSize(width: side, height: side)
        for accent in [Accent.amber, Accent(64, 170, 255)] {
            let palette = Palette(accent: accent)
            let color = Lamp.listening.color(accent)
            for degrees in [0.0, 90, 200] {
                let old = try CompositorLookTests.swiftUI(
                    ListenArcView.still(color, palette).rotationEffect(.degrees(degrees)).environment(\.palette, palette), size)
                let v = ListenArcLayer.ArcView(frame: .zero)
                v.set(color: NSColor(color), glow: HouseGlow.scaled(HouseGlow.Full.litChip[0]), spinning: false)
                _ = CompositorLookTests.layer(v, size)
                v.arc.setAffineTransform(CGAffineTransform(rotationAngle: .pi / 2 - CGFloat(degrees) * .pi / 180))
                let new = CompositorLookTests.layer(v, size)
                let d = CompositorLookTests.diff(old, new)
                let tag = "arc-\(accent == .amber ? "amber" : "blue")-\(Int(degrees))"
                try CompositorLookTests.write(old, "\(tag)-before.png", out)
                try CompositorLookTests.write(new, "\(tag)-after.png", out)
                print("LOOK \(tag): \(d)")
                XCTAssertLessThan(d.mean, 0.5, tag)
                XCTAssertLessThan(Double(d.over8) / Double(d.pixels), 0.005, tag)
            }
        }
    }

    func testSweepLooksTheSameOnTheCompositor() throws {
        let out = try SnapshotOutput.folder(for: self)
        let size = CGSize(width: 240, height: Sweep.height)
        let palette = Palette(accent: .amber)
        let w = size.width * Sweep.share
        for offset in [-w, 0, w * 1.25] {
            let old = try CompositorLookTests.swiftUI(
                ZStack(alignment: .leading) {
                    palette.a4
                    palette.a1.frame(width: w).offset(x: offset)
                }.clipShape(RoundedRectangle(cornerRadius: Sweep.radius)), size)
            let v = SweepLayer.BarView(frame: .zero)
            v.set(track: NSColor(palette.a4), bar: NSColor(palette.a1), moving: false)
            _ = CompositorLookTests.layer(v, size)
            v.bar.position.x = offset
            let new = CompositorLookTests.layer(v, size)
            let d = CompositorLookTests.diff(old, new)
            let tag = "sweep-\(Int(offset))"
            try CompositorLookTests.write(old, "\(tag)-before.png", out)
            try CompositorLookTests.write(new, "\(tag)-after.png", out)
            print("LOOK \(tag): \(d)")
            XCTAssertLessThan(d.mean, 0.5, tag)
            XCTAssertLessThan(Double(d.over8) / Double(d.pixels), 0.01, tag)
        }
    }

    func testMeterLooksTheSameOnTheCompositor() throws {
        let out = try SnapshotOutput.folder(for: self)
        let size = LiveMeter.size(gap: 1)
        for hc in [false, true] {
            var palette = Palette(accent: .amber)
            palette.highContrast = hc
            for level: Float in [0, 0.45, 1] {
                let old = try CompositorLookTests.swiftUI(
                    MeterSegments(level: level, listening: true, gap: 1).environment(\.palette, palette), size)
                let v = LiveMeter.MeterView(level: LiveLevel())
                _ = CompositorLookTests.layer(v, size)
                v.set(colors: MeterLook.colors(palette).map { NSColor($0) }, unlit: MeterLook.unlit(palette), gap: 1, listening: true)
                v.draw(level)
                let new = CompositorLookTests.layer(v, size)
                let d = CompositorLookTests.diff(old, new)
                let tag = "meter-\(hc ? "hc" : "plain")-\(Int(level * 100))"
                try CompositorLookTests.write(old, "\(tag)-before.png", out)
                try CompositorLookTests.write(new, "\(tag)-after.png", out)
                print("LOOK \(tag): \(d)")
                XCTAssertLessThan(d.mean, 0.5, tag)
                XCTAssertLessThanOrEqual(d.max, 32, "\(tag): a segment moved or changed colour, not just a rounded corner's edge")
            }
        }
    }

    func testCompositorViewsNeverTakeClicks() {
        let v = ListenArcLayer.ArcView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertNil(v.hitTest(NSPoint(x: 50, y: 50)))
        let b = SweepLayer.BarView(frame: NSRect(x: 0, y: 0, width: 100, height: 3))
        XCTAssertNil(b.hitTest(NSPoint(x: 50, y: 1)))
    }

    func testSpinRunsOnTheCompositorAtTheOldSpeed() throws {
        let v = ListenArcLayer.ArcView(frame: NSRect(x: 0, y: 0, width: Dial.side, height: Dial.side))
        v.set(color: .orange, glow: nil, spinning: true)
        let a = try XCTUnwrap(v.arc.animation(forKey: "spin") as? CABasicAnimation)
        XCTAssertEqual(a.duration, 1.6)
        XCTAssertEqual(a.repeatCount, .infinity)
        XCTAssertEqual(try XCTUnwrap(a.fromValue as? CGFloat), .pi / 2, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(a.toValue as? CGFloat), .pi / 2 - 2 * .pi, accuracy: 1e-9)
        v.set(color: .orange, glow: nil, spinning: false)
        XCTAssertNil(v.arc.animation(forKey: "spin"))
    }
}
