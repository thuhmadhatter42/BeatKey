import AppKit
import SwiftUI
import XCTest
@testable import BeatKey

/// COLOR (the display colour) and the per-surface ADVANCED box (J 2026-11-09).
final class AccentTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = TestPrefs.name("AccentTests.")
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    // MARK: colour

    func testAmberIsTheDefaultAndMatchesTheDesign() {
        let a = AccentSettings(defaults: defaults)
        XCTAssertEqual(a.effective, .amber)
        XCTAssertEqual(Accent.amber.contrast(with: .lcd), 10.8, accuracy: 0.1)
        XCTAssertEqual(Accent.amber.ink, Accent.amberInk)
        XCTAssertEqual(Palette().accent.r, 255); XCTAssertEqual(Palette().accent.g, 176); XCTAssertEqual(Palette().accent.b, 32)
    }

    func testPersistenceRoundTrip() {
        let a = AccentSettings(defaults: defaults)
        let blue = Accent(80, 170, 255)
        a.set(blue)
        XCTAssertEqual(defaults.array(forKey: AccentSettings.key) as? [Double], [80, 170, 255])
        XCTAssertEqual(a.effective, blue)
        let b = AccentSettings(defaults: defaults)      // the next launch
        XCTAssertEqual(b.effective, blue)
    }

    func testUnreadableStoredValueFallsBackToAmber() {
        defaults.set("purple", forKey: AccentSettings.key)
        XCTAssertEqual(AccentSettings(defaults: defaults).effective, .amber)
        defaults.set([1.0, 2.0], forKey: AccentSettings.key)
        XCTAssertEqual(AccentSettings(defaults: defaults).effective, .amber)
    }

    func testReset() {
        let a = AccentSettings(defaults: defaults)
        a.set(Accent(60, 220, 120))
        a.reset()
        XCTAssertEqual(a.effective, .amber)
        XCTAssertNil(defaults.object(forKey: AccentSettings.key))
        XCTAssertEqual(AccentSettings(defaults: defaults).effective, .amber)
    }

    func testInkFollowsLuminance() {
        for light in [Accent(255, 255, 120), Accent(120, 255, 160), Accent(160, 200, 255)] {
            XCTAssertLessThan(light.ink.luminance, 0.05, "\(light.described)")
            XCTAssertGreaterThan(light.contrast(with: light.ink), 7)
        }
        for dark in [Accent(20, 20, 140), Accent(90, 0, 40), Accent(30, 30, 30)] {
            XCTAssertEqual(dark.ink, Accent.lightInk, "\(dark.described)")
        }
        XCTAssertEqual(NSColor(Palette(accent: Accent(255, 255, 120)).ink).usingColorSpace(.sRGB)!.redComponent, 25.5 / 255, accuracy: 0.01)
    }

    private func shown(_ pick: Accent) -> Accent {
        let a = AccentSettings(defaults: defaults)
        a.set(pick)
        return a.effective
    }

    private func hsbPick(_ degrees: Int, _ s: Double, _ v: Double) -> Accent {
        WheelColor(hue: Double(degrees % 360), saturation: s, value: v).accent
    }

    private func needed(_ pick: Accent) -> Double {
        let high = max(pick.r, pick.g, pick.b), low = min(pick.r, pick.g, pick.b)
        guard high > low else { return 7.0 }
        let c = NSColor(srgbRed: CGFloat(pick.r / 255), green: CGFloat(pick.g / 255), blue: CGFloat(pick.b / 255), alpha: 1)
        let degrees = Double(min(c.hueComponent, 1 - c.hueComponent)) * 360
        guard degrees < 60 else { return 7.0 }
        return 7.0 - (7.0 - 4.946) * (1 + cos(Double.pi * degrees / 60)) / 2 * (high - low) / high
    }

    private func everyPick() -> [Accent] {
        var picks = [Accent(0, 0, 0), Accent(1, 1, 1), Accent(30, 30, 30), Accent(128, 128, 128), Accent(255, 255, 255),
                     Accent(100, 0, 0), Accent(90, 0, 40), Accent(10, 20, 90), Accent(0, 0, 255)]
        for degrees in 0..<360 {
            for s in [1.0, 0.8, 0.5] {
                for v in [1.0, 0.6, 0.2, 0.05] { picks.append(hsbPick(degrees, s, v)) }
            }
        }
        return picks
    }

    func testEveryPickReadsOnEveryDarkGround() {
        let grounds: [(String, Accent, Double)] = [("lcd", .lcd, 1.0), ("backdrop", Plate.backdrop, 0.98),
                                                   ("surface", Plate.surface, 0.91), ("raised", Plate.raised, 0.87)]
        var failures: [String] = []
        for pick in everyPick() {
            let out = shown(pick), floor = needed(pick)
            for (name, ground, share) in grounds where out.contrast(with: ground) < floor * share - 0.01 {
                failures.append("\(pick.described) shown \(out.described) on \(name): \(out.contrast(with: ground)) < \(floor * share)")
            }
            if out.contrast(with: out.ink) < 4.5 { failures.append("ink on \(out.described): \(out.contrast(with: out.ink))") }
        }
        XCTAssertEqual(failures.count, 0, failures.prefix(8).joined(separator: "\n"))
    }

    func testTrueRedStaysTrueRed() {
        XCTAssertEqual(shown(Accent(255, 0, 0)), Accent(255, 0, 0))
        XCTAssertEqual(shown(Accent(255, 38, 0)), Accent(255, 38, 0))
        for dark in [Accent(100, 0, 0), Accent(230, 0, 0), Accent(40, 0, 0)] {
            let out = shown(dark)
            XCTAssertEqual(out.r, 255, accuracy: 0.5, dark.described)
            XCTAssertLessThan(out.g, 1, dark.described)
            XCTAssertLessThan(out.b, 1, dark.described)
        }
        let brick = shown(Accent(200, 30, 30))
        XCTAssertLessThan(brick.g, 45)
        XCTAssertEqual(brick.g, brick.b, accuracy: 0.5)
    }

    func testColoursAwayFromRedLookAsTheyDidBefore() {
        let before: [(Accent, Accent)] = [
            (Accent(10, 20, 90), Accent(129.28, 144.996, 255)),
            (Accent(0, 0, 255), Accent(141.59, 141.59, 255)),
            (Accent(0, 0, 0), Accent(153.662, 153.662, 153.662)),
            (Accent(128, 128, 128), Accent(153.662, 153.662, 153.662)),
            (Accent(0, 90, 30), Accent(0, 177.997, 59.332)),
            (Accent(90, 0, 120), Accent(217.507, 105.03, 255)),
            (Accent(177.8911820950342, 123.1433059226538, 255), Accent(180.216, 127.119, 255)),
        ]
        for (pick, old) in before {
            let out = shown(pick)
            XCTAssertEqual(out.r, old.r, accuracy: 0.01, pick.described)
            XCTAssertEqual(out.g, old.g, accuracy: 0.01, pick.described)
            XCTAssertEqual(out.b, old.b, accuracy: 0.01, pick.described)
        }
    }

    func testNoJumpBetweenNeighbouringHues() {
        for s in [1.0, 0.8, 0.6, 0.3] {
            for v in [1.0, 0.7, 0.5, 0.2, 0.05] {
                var last = shown(hsbPick(0, s, v))
                for degrees in 1...360 {
                    let out = shown(hsbPick(degrees, s, v))
                    let step = max(abs(out.r - last.r), abs(out.g - last.g), abs(out.b - last.b))
                    XCTAssertLessThan(step, 11, "s \(s) v \(v) hue \(degrees): \(last.described) to \(out.described)")
                    last = out
                }
            }
        }
    }

    func testTheSavedPickIsNeverOverwritten() {
        for pick in [Accent(10, 20, 90), Accent(100, 0, 0), Accent(0, 0, 0)] {
            let a = AccentSettings(defaults: defaults)
            a.set(pick)
            XCTAssertNotEqual(a.effective, pick, "\(pick.described) is shown lifted")
            XCTAssertEqual(AccentSettings.load(defaults), pick)
            XCTAssertEqual(AccentSettings(defaults: defaults).effective, a.effective)
            XCTAssertEqual(AccentSettings.load(defaults), pick)
        }
    }

    func testStepsAndHighContrastFollowTheAccent() {
        var p = Palette(accent: Accent(60, 220, 120))
        let a2 = NSColor(p.a2).usingColorSpace(.sRGB)!
        XCTAssertEqual(a2.greenComponent, 220 / 255, accuracy: 0.01)
        XCTAssertEqual(a2.alphaComponent, 0.75, accuracy: 0.01)
        p.highContrast = true
        XCTAssertEqual(NSColor(p.a2).usingColorSpace(.sRGB)!.alphaComponent, 1, accuracy: 0.01)
        XCTAssertEqual(NSColor(p.amber(0.62)).usingColorSpace(.sRGB)!.alphaComponent, 1, accuracy: 0.01)
    }

    func testDragIsCoalescedAndTheLastPickLands() {
        let a = AccentSettings(defaults: defaults)
        a.set(.amber)                              // just applied: the next drags wait their turn
        a.drag(Accent(255, 0, 0))
        a.drag(Accent(0, 255, 0))
        a.drag(Accent(120, 200, 255))
        let end = Date().addingTimeInterval(0.3)
        while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(a.effective, Accent(120, 200, 255))
    }

    func testPanelColourConvertsToSRGB() {
        let c = NSColor(calibratedRed: 0.2, green: 0.4, blue: 0.9, alpha: 1)
        XCTAssertNotNil(Accent(c))
        XCTAssertEqual(Accent(NSColor(srgbRed: 1, green: 176 / 255, blue: 32 / 255, alpha: 1)), .amber)
    }

    func testHelpLines() {
        XCTAssertTrue(HelpText.all.contains { $0.title == "COLOR" })
        XCTAssertTrue(HelpText.all.contains { $0.title == "ADVANCED" })
        XCTAssertEqual(HelpText.problems(), [])
    }

    // MARK: ADVANCED: the window's own (the pocket has none since option C)

    func testAdvancedIsTheWindowsAndPersists() {
        let d = DisplaySettings(defaults: defaults)
        XCTAssertFalse(d.advanced)
        d.advanced.toggle()
        XCTAssertEqual(defaults.bool(forKey: DisplaySettings.advancedKey), true)
        XCTAssertTrue(DisplaySettings(defaults: defaults).advanced)
    }

    // MARK: offscreen renders (swift test --filter AccentTests/testRender)

    @MainActor
    func testRenderColours() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        Pocket.snapshot = true
        defer { Pocket.snapshot = false }
        let out = try SnapshotOutput.folder(for: self)
        var palette = Palette()
        func write<V: View>(_ v: V, _ name: String, crop bottom: CGFloat? = nil) throws {
            let r = ImageRenderer(content: v.environment(\.palette, palette).environment(\.colorScheme, .dark))
            r.scale = 2
            guard var cg = r.cgImage else { return XCTFail("no image for \(name)") }
            if let b = bottom, let c = cg.cropping(to: CGRect(x: 0, y: CGFloat(cg.height) - b * 2,
                                                             width: CGFloat(cg.width), height: b * 2)) { cg = c }
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
            try png.write(to: out.appendingPathComponent("\(name).png"))
        }

        let chroma = [0.2, 0.05, 0.3, 0.9, 0.1, 0.4, 0.08, 0.7, 0.15, 0.3, 0.85, 0.1]
        let r = Result(file: URL(fileURLWithPath: "/x/Beats/Beat A.wav"), name: "Beat A.wav", bpm: "128.0",
                       keys: [("Ebm", 86), ("Gb", 9), ("Bbm", 5)], bpmExact: 128.04, tuningCents: 12, chroma: chroma)
        var s = PocketState()
        s.source = "System Audio"
        s.daw = "Pro Tools"
        s.readout = .result(r, page: nil, download: true, options: ResultOptions(
            factor: .one, tuning: Tuning.meter(12, reference: 440), onCycleTempo: {}))
        s.recents = [Reading(r)]
        s.harmony = HarmonyPrefs(matchKey: "Fm")
        var adv = s
        adv.advanced = true

        let picks: [(String, Accent)] = [("amber", .amber), ("blue", Accent(70, 150, 255)), ("green", Accent(60, 225, 120)),
                                         ("red", Accent(255, 0, 0)), ("navy", Accent(10, 20, 90))]
        for (name, a) in picks {
            let shownAs = AccentSettings(defaults: defaults)
            shownAs.set(a)
            palette.accent = shownAs.effective
            try write(FaceplateFace(state: s, picked: [], url: .constant(""), fieldFocused: .constant(false),
                                    pickFocused: .constant(false)), "window-\(name)")
            try write(PocketView(state: s), "pocket-\(name)")
        }
        palette.accent = .amber
        try write(FaceplateFace(state: adv, picked: [], url: .constant(""), fieldFocused: .constant(false),
                                pickFocused: .constant(false)), "window-advanced-amber")
        try write(FaceplateFace(state: s, picked: [], url: .constant(""), fieldFocused: .constant(false),
                                pickFocused: .constant(false)), "window-footer", crop: 44)
        try write(PocketView(state: s), "pocket-footer", crop: 40)
    }
}
