import AppKit
import SwiftUI
import XCTest
@testable import BeatKey

@MainActor
final class FaceRenderTests: XCTestCase {
    override func tearDown() {
        Pocket.snapshot = false
        super.tearDown()
    }

    private func sample(_ surface: FaceSurface, advanced: Bool) -> PocketState {
        let r = Result(file: URL(fileURLWithPath: "/x/Beats/Beat A.wav"), name: "Beat A", bpm: "128.0",
                       keys: [("Ebm", 86), ("Gb", 9), ("Bbm", 5)], bpmExact: 128.04, tuningCents: 12,
                       chroma: [0.22, 0.05, 0.33, 1, 0.11, 0.44, 0.09, 0.78, 0.17, 0.33, 0.95, 0.11])
        var s = PocketState()
        s.surface = surface
        s.source = "System Audio"
        s.daw = "Pro Tools"
        s.clipboardLink = "https://youtu.be/x"
        s.recents = [Reading(r)]
        s.advanced = advanced
        s.harmony = HarmonyPrefs(quality: .triad, voicing: .root, bars: 1, matchKey: "Fm")
        let live: (lamp: Lamp, status: String, source: String)? =
            surface.inHost ? (.locked, "LOCKED", surface == .suite ? "AUDIOSUITE SELECTION" : "TRACK INPUT") : nil
        s.readout = .result(r, page: nil, download: false, options: ResultOptions(
            factor: .one, tuning: Tuning.meter(12, reference: 440), onCycleTempo: {}, live: live))
        if surface == .suite { s.source = "AudioSuite selection"; s.sessionTempo = "128.00" }
        if surface == .plugin { s.canAnalyzeSelection = true; s.listening = true; s.source = "Track input"; s.sessionTempo = "128.00" }
        return s
    }

    private func plain(_ s: PocketState, picked: [URL] = []) -> FaceplateFace {
        FaceplateFace(state: s, picked: picked, url: .constant(s.url), fieldFocused: .constant(false), pickFocused: .constant(false))
    }

    private func face(_ s: PocketState, picked: [URL] = []) -> some View {
        plain(s, picked: picked).environment(\.colorScheme, .dark)
    }

    func testEverySurfaceFillsExactlyItsSize() {
        Pocket.snapshot = true
        for surface in FaceSurface.allCases {
            for advanced in [false, true] {
                for listening in [false, true] where surface.showsListen || !listening {
                    var s = sample(surface, advanced: advanced)
                    if surface.showsListen { s.listening = listening }
                    let want = FaceplateFace.size(surface, advanced: advanced)
                    XCTAssertEqual(NSHostingView(rootView: face(s)).fittingSize, want, "\(surface)")
                    let front = plain(s).front.frame(width: FaceplateFace.frontWidth(surface))
                    XCTAssertEqual(NSHostingView(rootView: front).fittingSize.height, want.height, accuracy: 0.5,
                                   "\(surface): the rows do not add up to the face's height")
                }
            }
        }
        XCTAssertEqual(FaceplateFace.size(.plugin, advanced: false), FaceplateFace.size(.suite, advanced: false))
    }

    func testEachSurfaceShowsOnlyItsOwnControls() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        Pocket.snapshot = true
        var placed = Set<String>()
        HelpTipLogic.onPlace = { placed.insert($0.tip) }
        defer { HelpTipLogic.onPlace = nil }
        let everywhere: [HelpTip] = [HelpText.status, HelpText.help, HelpText.keyDial, HelpText.bpm, HelpText.tempoFactor, HelpText.manual,
                                     HelpText.topKeys, HelpText.keyboard, HelpText.scale, HelpText.tuning, HelpText.linkField,
                                     HelpText.download, HelpText.exportMidi, HelpText.autoTune, HelpText.sendDAW, HelpText.recent,
                                     HelpText.color, HelpText.advanced, HelpText.keyWheel, HelpText.notesHeard, HelpText.chords,
                                     HelpText.bars, HelpText.quality, HelpText.voicing, HelpText.borrowed, HelpText.matchTo, HelpText.matchShift]
        let only: [(HelpTip, [FaceSurface])] = [
            (HelpText.listen, [.bar, .app]), (HelpText.source, [.bar, .app]), (HelpText.hold, [.bar, .app]),
            (HelpText.reset, FaceSurface.allCases), (HelpText.downloadFormat, [.bar, .app]), (HelpText.openAudio, [.app]),
            (HelpText.findKey, [.bar, .app]), (HelpText.showInFinder, [.app]), (HelpText.openWindow, [.bar]),
            (HelpText.settings, [.bar, .app]), (HelpText.report, [.app, .plugin, .suite]), (HelpText.mini, [.bar, .app]),
            (HelpText.importAudio, [.plugin, .suite]), (HelpText.analyzeSelection, [.plugin])]
        for surface in FaceSurface.allCases {
            var s = sample(surface, advanced: true)
            s.help = true
            if surface.showsListen { s.listening = true }
            func shows(_ t: HelpTip) -> Bool {
                placed = []
                _ = ImageRenderer(content: face(s).environment(\.helpTipForced, t.id)).cgImage
                return placed.contains(t.id)
            }
            for t in everywhere { XCTAssertTrue(shows(t), "\(surface) lost \(t.title)") }
            for (t, on) in only { XCTAssertEqual(shows(t), on.contains(surface), "\(surface): \(t.title)") }
        }
    }

    func testTheWheelGivesBackTheColorItIsHanded() {
        for a in [Accent.amber, Accent(64, 170, 255), Accent(255, 64, 160), Accent(120, 230, 90), Accent(0, 0, 0), Accent(240, 240, 235)] {
            let c = WheelColor(a), b = c.accent
            for (x, y) in [(a.r, b.r), (a.g, b.g), (a.b, b.b)] { XCTAssertEqual(x, y, accuracy: 0.01, a.described) }
            let d = c.aimed(at: c.position(side: 176), side: 176)
            XCTAssertEqual(d.saturation, c.saturation, accuracy: 0.001)
            if c.saturation > 0 { XCTAssertEqual(d.hue, c.hue, accuracy: 0.01) }
        }
        XCTAssertEqual(WheelColor(.amber).aimed(at: CGPoint(x: 900, y: 88), side: 176).saturation, 1)
    }

    func testRenderEverySurface() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        Pocket.snapshot = true
        let out = try SnapshotOutput.folder(for: self)
        func write<V: View>(_ v: V, _ name: String, _ accent: Accent = .amber) throws {
            let rr = ImageRenderer(content: v.environment(\.palette, Palette(accent: accent)))
            rr.scale = 2
            let cg = try XCTUnwrap(rr.cgImage, name)
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
            try png.write(to: out.appendingPathComponent("face-\(name).png"))
        }
        for surface in FaceSurface.allCases {
            for advanced in [false, true] {
                try write(face(sample(surface, advanced: advanced)), "\(surface)-\(advanced ? "open" : "closed")")
            }
        }
        var tip = sample(.bar, advanced: true)
        tip.help = true
        try write(face(tip).environment(\.helpTipForced, HelpText.matchTo.id), "bar-help-tip")
        try write(face(sample(.plugin, advanced: true)), "plugin-open-blue", Accent(64, 170, 255))
        var wheel = sample(.plugin, advanced: false)
        wheel.colorOpen = true
        wheel.wheelColor = Accent(64, 170, 255)
        try write(face(wheel), "plugin-color-wheel", Accent(64, 170, 255))
        var live = sample(.bar, advanced: false)
        live.listening = true
        live.level = 0.7
        try write(face(live), "bar-listening")
        var held = sample(.bar, advanced: false)
        held.held = true
        try write(face(held), "bar-held")
        var noSelection = sample(.plugin, advanced: false)
        noSelection.canAnalyzeSelection = false
        XCTAssertEqual(NSHostingView(rootView: plain(noSelection).front.frame(width: FaceplateFace.frontWidth(.plugin))).fittingSize.height,
                       FaceplateFace.size(.plugin, advanced: false).height, accuracy: 0.5)
        try write(face(noSelection), "plugin-no-selection")
        var said = sample(.plugin, advanced: false)
        said.status = FaceStatus(text: "Beat Key's app did not answer. Open it and press the button again.", kind: .error)
        try write(face(said), "plugin-status")
        var pages = sample(.app, advanced: false)
        pages.readout = .result(pages.result!, page: "2 OF 3", download: false, options: pages.options!)
        pages.held = true
        try write(face(pages, picked: [URL(fileURLWithPath: "/x/Beat B.wav")]), "app-pages-held")
        var failed = sample(.suite, advanced: false)
        failed.readout = .error("THIS INSTANCE IS CLOSED", download: false, hint: "CLOSE THIS WINDOW AND OPEN IT AGAIN")
        try write(face(failed), "suite-error")
        var menu = sample(.plugin, advanced: false)
        menu.downloadMenu = DownloadMenu()
        try write(face(menu), "plugin-download-menu")
    }
}
