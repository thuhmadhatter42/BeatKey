import AppKit
import SwiftUI
import XCTest
@testable import BeatKey

final class ColourShotsRenderTests: XCTestCase {
    private func reading() -> Result {
        Result(file: URL(fileURLWithPath: "/x/Beats/Some Beat.mp3"), name: "Some Beat.mp3", bpm: "140.00",
               keys: [("Cm", 88), ("Eb", 7), ("Gm", 3)], bpmExact: 140.00, tuningCents: 3)
    }

    private func png(_ cg: CGImage) throws -> Data {
        try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
    }

    @MainActor
    func testRenderColourShots() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        Pocket.snapshot = true
        defer { Pocket.snapshot = false }
        let out = try SnapshotOutput.folder(for: self)

        let blue = Accent(64, 170, 255), pink = Accent(255, 64, 160), teal = Accent(64, 220, 200)
        let violet = Accent(255, 140, 30), red = Accent(255, 80, 70), lime = Accent(120, 230, 90)
        let gold = Accent(255, 200, 40), white = Accent(240, 240, 235)

        func render<V: View>(_ v: V, _ accent: Accent) throws -> CGImage {
            let r = ImageRenderer(content: v.environment(\.palette, Palette(accent: accent)).environment(\.colorScheme, .dark))
            r.scale = 2
            return try XCTUnwrap(r.cgImage)
        }
        func save(_ cg: CGImage, _ name: String) throws {
            try png(cg).write(to: out.appendingPathComponent("\(name).png"))
        }
        func crop(_ cg: CGImage, x: Int, y: Int, w: Int, h: Int) throws -> CGImage {
            try XCTUnwrap(cg.cropping(to: CGRect(x: x, y: y, width: w, height: h)))
        }
        func window(_ s: PocketState) -> FaceplateFace {
            FaceplateFace(state: s, picked: [], url: .constant(s.url), fieldFocused: .constant(false),
                          pickFocused: .constant(false))
        }

        let r = reading()
        var file = PocketState()
        file.source = "System Audio"
        file.daw = "Pro Tools"
        file.readout = .result(r, page: nil, download: true, options: ResultOptions(
            factor: .one, tuning: Tuning.meter(3, reference: 440), onCycleTempo: {}))
        file.recents = [Reading(r)]

        var adv = file
        adv.advanced = true
        adv.harmony = HarmonyPrefs(matchKey: "Dm")

        let win = try render(window(file), blue)
        try save(win, "beat-key-0187-a-window-blue")

        try save(try render(PocketView(state: file), pink), "beat-key-0187-b-panel-pink")

        let wheel = try render(window(adv), teal)
        try save(wheel, "beat-key-0187-c-advanced-wheel-teal")

        let match = try render(window(adv), violet)
        try save(try crop(match, x: 928, y: 660, w: 800, h: 620), "beat-key-0187-d-chords-match-to-orange")

        let link = try render(window(file), red)
        try save(try crop(link, x: 0, y: 850, w: 928, h: 240), "beat-key-0187-e-link-field-red")

        let send = try render(window(file), lime)
        try save(try crop(send, x: 0, y: 1120, w: 928, h: 100), "beat-key-0187-f-send-buttons-lime")

        let panel = NSColorPanel.shared
        panel.mode = .wheel
        panel.showsAlpha = false
        panel.color = gold.nsColor
        let content = try XCTUnwrap(panel.contentView)
        content.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(content.bitmapImageRepForCachingDisplay(in: content.bounds))
        content.cacheDisplay(in: content.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(
            to: out.appendingPathComponent("beat-key-0187-g-colour-wheel-gold.png"))

        let readout = MenuBarReadout.of(r)
        let bar = NSImage(size: NSSize(width: 150, height: 24), flipped: false) { rect in
            NSAppearance(named: .darkAqua)!.performAsCurrentDrawingAppearance {
                NSColor(srgbRed: 0.14, green: 0.14, blue: 0.15, alpha: 1).setFill()
                rect.fill()
                let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
                let text = NSAttributedString(string: (readout.text ?? "") + " ", attributes: [
                    .font: font, .foregroundColor: NSColor.white])
                let key = MenuBarImage.make(readout.lamp, palette: Palette(accent: white))!
                let width = text.size().width + key.size.width
                let x = (rect.width - width) / 2
                text.draw(at: NSPoint(x: x, y: (rect.height - text.size().height) / 2))
                key.draw(in: NSRect(x: x + text.size().width, y: (rect.height - key.size.height) / 2,
                                    width: key.size.width, height: key.size.height))
            }
            return true
        }
        var box = NSRect(origin: .zero, size: bar.size)
        let barCG = try XCTUnwrap(bar.cgImage(forProposedRect: &box, context: nil, hints: [.ctm: AffineTransform(scale: 2)]))
        try save(barCG, "beat-key-0187-h-menu-bar-readout")
    }
}
