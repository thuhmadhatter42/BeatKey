import AppKit
import SwiftUI
import XCTest
@testable import BeatKey

private struct SitePalette: Decodable {
    struct Swatch: Decodable {
        let slot: String
        let name: String
        let hex: String

        func accent() throws -> Accent {
            let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
            guard digits.count == 6, let v = UInt32(digits, radix: 16) else { throw Refused("\(name): \(hex) is not a colour") }
            let accent = Accent(Double((v >> 16) & 0xff), Double((v >> 8) & 0xff), Double(v & 0xff))
            return accent
        }
    }

    struct Refused: Error, CustomStringConvertible {
        let description: String
        init(_ text: String) { description = text }
    }

    let colors: [Swatch]

    static func all(at path: String) throws -> [String: SitePalette] {
        try JSONDecoder().decode([String: SitePalette].self, from: Data(contentsOf: URL(fileURLWithPath: path)))
    }

    func accent(_ slot: String) throws -> Accent {
        guard let swatch = colors.first(where: { $0.slot == slot }) else { throw Refused("no colour for \(slot)") }
        return try swatch.accent()
    }
}

private enum Shown {
    static func reading() -> Result {
        Result(file: URL(fileURLWithPath: "/x/Beats/Some Beat.mp3"), name: "Some Beat.mp3", bpm: "140.00",
               keys: [("Cm", 88), ("Eb", 7), ("Gm", 3)], bpmExact: 140.00, tuningCents: 3)
    }

    static func file() -> PocketState {
        var s = PocketState()
        s.source = "System Audio"
        s.daw = "Pro Tools"
        s.readout = .result(reading(), page: nil, download: true, options: ResultOptions(
            factor: .one, tuning: Tuning.meter(3, reference: 440), onCycleTempo: {}))
        s.recents = [Reading(reading())]
        return s
    }

    static func advanced() -> PocketState {
        var s = file()
        s.advanced = true
        s.harmony = HarmonyPrefs(matchKey: "Dm")
        return s
    }

    static func everything() -> PocketState {
        var s = advanced()
        var heard = reading()
        heard.chroma = [1, 0.08, 0.45, 0.75, 0.1, 0.5, 0.07, 0.85, 0.42, 0.1, 0.5, 0.12]
        s.readout = .result(heard, page: nil, download: true, options: ResultOptions(
            factor: .one, tuning: Tuning.meter(3, reference: 440), onCycleTempo: {}))
        return s
    }

    static func plugin() -> PocketState {
        let track = Result(file: URL(fileURLWithPath: "/plugin-song-1"), name: "Track input", bpm: "89.01",
                           keys: [("Fm", 82), ("Bbm", 8), ("Bb", 5)], bpmExact: 89.01, tuningCents: -2.9)
        var s = PocketState()
        s.surface = .plugin
        s.readout = .result(track, page: nil, download: false, options: ResultOptions(
            factor: .one, tuning: Tuning.meter(-2.9, reference: 440), onCycleTempo: {},
            live: (.locked, "LOCKED 82%", "TRACK INPUT")))
        s.listening = true
        s.source = "Track input"
        s.daw = "Live"
        s.level = 0.7
        s.status = FaceStatus(text: "Session 89.00")
        return s
    }
}

private struct Pixels {
    let width: Int
    let height: Int
    var bytes: [UInt8]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        bytes = [UInt8](repeating: 0, count: width * height * 4)
    }

    init(_ cg: CGImage) throws {
        self.init(width: cg.width, height: cg.height)
        let (w, h) = (width, height)
        try bytes.withUnsafeMutableBytes { raw in
            let context = try XCTUnwrap(CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8,
                                                  bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        }
    }

    func image() throws -> CGImage {
        let provider = try XCTUnwrap(CGDataProvider(data: Data(bytes) as CFData))
        return try XCTUnwrap(CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                                     bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                                     provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent))
    }
}

private struct Recolour {
    let neutral: Pixels
    let mask: Pixels

    init(_ shots: [(accent: Accent, pixels: Pixels)]) {
        let first = shots[0].pixels, n = Double(shots.count)
        let a = (0..<3).map { c in shots.map { [$0.accent.r, $0.accent.g, $0.accent.b][c] } }
        let meanA = a.map { $0.reduce(0, +) / n }
        let lean = (0..<3).map { c in a[c].map { $0 - meanA[c] } }
        let spread = lean.reduce(0) { $0 + $1.reduce(0) { $0 + $1 * $1 } }
        var neutral = Pixels(width: first.width, height: first.height), mask = neutral
        for p in stride(from: 0, to: first.bytes.count, by: 4) {
            var meanOut = [0.0, 0.0, 0.0], together = 0.0
            for c in 0..<3 {
                for s in 0..<shots.count {
                    let out = Double(shots[s].pixels.bytes[p + c])
                    meanOut[c] += out / n
                    together += lean[c][s] * out
                }
            }
            let alpha = UInt8((min(1, max(0, together / spread)) * 255).rounded())
            let k = Double(alpha) / 255
            for c in 0..<3 {
                neutral.bytes[p + c] = UInt8(min(255, max(0, meanOut[c] - k * meanA[c])).rounded())
            }
            neutral.bytes[p + 3] = 255
            mask.bytes[p + 3] = alpha
        }
        self.neutral = neutral
        self.mask = mask
    }

    func worstAndMeanError(_ accent: Accent, against truth: Pixels) -> (p999: Double, mean: Double) {
        let a = [accent.r, accent.g, accent.b]
        var errors: [Double] = []
        errors.reserveCapacity(truth.bytes.count / 4)
        for p in stride(from: 0, to: truth.bytes.count, by: 4) {
            let k = Double(mask.bytes[p + 3]) / 255
            errors.append((0..<3).map { abs(min(255, Double(neutral.bytes[p + $0]) + a[$0] * k) - Double(truth.bytes[p + $0])) }.max()!)
        }
        errors.sort()
        return (errors[errors.count * 999 / 1000], errors.reduce(0, +) / Double(errors.count))
    }
}

final class ColourShotsRenderTests: XCTestCase {
    @MainActor @available(macOS 13.0, *)
    private func render<V: View>(_ view: V, _ accent: Accent) throws -> CGImage {
        let r = ImageRenderer(content: view.environment(\.palette, Palette(accent: accent))
            .environment(\.accent, accent).environment(\.colorScheme, .dark))
        r.scale = 2
        return try XCTUnwrap(r.cgImage)
    }

    private func face(_ s: PocketState) -> FaceplateFace {
        FaceplateFace(state: s, picked: [], url: .constant(s.url), fieldFocused: .constant(false),
                      pickFocused: .constant(false))
    }

    private func pluginFace() -> some View {
        let size = FaceplateFace.pluginSize(advanced: false)
        return face(Shown.plugin())
            .frame(width: size.width, height: size.height).background(Theme.desk)
    }

    private func hsb(_ h: Double, _ s: Double, _ b: Double) -> Accent {
        let c = NSColor(calibratedHue: h, saturation: s, brightness: b, alpha: 1).usingColorSpace(.sRGB)!
        return Accent(Double(c.redComponent) * 255, Double(c.greenComponent) * 255, Double(c.blueComponent) * 255)
    }

    private func crop(_ cg: CGImage, x: Int, y: Int, w: Int, h: Int) throws -> CGImage {
        try XCTUnwrap(cg.cropping(to: CGRect(x: x, y: y, width: w, height: h)))
    }

    private func menuBar(_ accent: Accent) throws -> CGImage {
        let readout = MenuBarReadout.of(Shown.reading())
        let bar = NSImage(size: NSSize(width: 150, height: 24), flipped: false) { rect in
            NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
                NSColor(srgbRed: 0.14, green: 0.14, blue: 0.15, alpha: 1).setFill()
                rect.fill()
                let text = NSAttributedString(string: (readout.text ?? "") + " ", attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium),
                    .foregroundColor: NSColor.white])
                let key = MenuBarImage.make(readout.lamp, palette: Palette(accent: accent))!
                let x = (rect.width - text.size().width - key.size.width) / 2
                text.draw(at: NSPoint(x: x, y: (rect.height - text.size().height) / 2))
                key.draw(in: NSRect(x: x + text.size().width, y: (rect.height - key.size.height) / 2,
                                    width: key.size.width, height: key.size.height))
            }
            return true
        }
        var box = NSRect(origin: .zero, size: bar.size)
        return try XCTUnwrap(bar.cgImage(forProposedRect: &box, context: nil, hints: [.ctm: AffineTransform(scale: 2)]))
    }

    @MainActor @available(macOS 13.0, *)
    private func shots(_ p: SitePalette) throws -> [String: CGImage] {
        let file = Shown.file(), advanced = Shown.advanced()
        return [
            "window": try render(face(file), p.accent("window")),
            "wheel": try render(face(advanced), p.accent("wheel")),
            "link": try crop(render(face(file), p.accent("link")), x: 0, y: 850, w: 928, h: 240),
            "menubar": try menuBar(p.accent("panel")),
            "panel": try render(PocketView(state: file), p.accent("panel")),
            "chords": try crop(render(face(advanced), p.accent("chords")), x: 928, y: 660, w: 800, h: 620),
            "send": try crop(render(face(file), p.accent("send")), x: 0, y: 1120, w: 928, h: 100),
            "plugin": try render(pluginFace(), p.accent("plugin")),
        ]
    }

    @MainActor
    func testRenderSitePalettes() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        guard let path = ProcessInfo.processInfo.environment["BEATKEY_SITE_PALETTES"] else {
            throw XCTSkip("BEATKEY_SITE_PALETTES names no palettes file")
        }
        Pocket.snapshot = true
        defer { Pocket.snapshot = false }
        let out = try SnapshotOutput.folder(for: self)
        for (name, palette) in try SitePalette.all(at: path) {
            for (slot, cg) in try shots(palette) {
                try write(cg, "\(name)-\(slot)", to: out)
            }
        }
    }

    private func write(_ cg: CGImage, _ name: String, to folder: URL) throws {
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
        try png.write(to: folder.appendingPathComponent("\(name).png"))
    }

    @MainActor
    func testRenderColourPicker() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        Pocket.snapshot = true
        defer { Pocket.snapshot = false }
        let out = try SnapshotOutput.folder(for: self)
        func app(_ accent: Accent) throws -> CGImage {
            let cg = try render(face(Shown.everything()), accent)
            return try crop(cg, x: 10, y: 6, w: cg.width - 20, h: cg.height - 14)
        }
        let around = try (0..<12).map { hue in
            let accent = hsb(Double(hue) / 12, hue % 2 == 0 ? 1 : 0.6, 1)
            return (accent: accent, pixels: try Pixels(app(accent)))
        }
        let recolour = Recolour(around)
        try write(recolour.neutral.image(), "picker-neutral", to: out)
        try write(recolour.mask.image(), "picker-mask", to: out)
        for (name, pick) in [("red", Accent(255, 0, 0)), ("orange", Accent(255, 128, 0)), ("yellow", Accent(255, 225, 60)),
                             ("green", Accent(0, 255, 0)), ("teal", Accent(0, 220, 190)), ("blue", Accent(70, 130, 255)),
                             ("violet", Accent(140, 80, 255)), ("pink", Accent(255, 120, 190)), ("white", Accent(250, 246, 240))] {
            let shown = pick
            let truth = try app(shown)
            try write(truth, "picker-true-\(name)", to: out)
            let error = recolour.worstAndMeanError(shown, against: try Pixels(truth))
            print("recolour \(name) \(pick.described) shown \(shown.described) p99.9 \(error.p999) mean \(error.mean)")
            XCTAssertLessThanOrEqual(error.p999, 36, name)
            XCTAssertLessThanOrEqual(error.mean, 0.5, name)
        }
    }
}
