import AppKit
import SwiftUI
import XCTest
@testable import BeatKey

final class PocketTests: XCTestCase {
    func result(_ keys: [(String, Int)] = [("Ebm", 85), ("F#", 8), ("Bbm", 4)], bpm: String? = "128.0",
                exact: Double? = 128.04, cents: Double? = nil, locked: Bool = true) -> Result {
        Result(file: URL(fileURLWithPath: "/x/Night Drive.wav"), name: "Night Drive.wav", bpm: bpm, keys: keys,
               bpmExact: exact, tuningCents: cents, keyLocked: locked)
    }

    // MARK: scale

    func testScaleOfMinorAndMajor() {
        let ebm = Scale.of("Ebm")!
        XCTAssertEqual(ebm.tonic, 3)
        XCTAssertTrue(ebm.minor)
        XCTAssertEqual(ebm.notes, [3, 5, 6, 8, 10, 11, 1])
        XCTAssertFalse(ebm.sharps)
        XCTAssertEqual(ebm.spelled, ["E♭", "F", "G♭", "A♭", "B♭", "C♭", "D♭"])
        let d = Scale.of("D")!
        XCTAssertEqual(d.notes, [2, 4, 6, 7, 9, 11, 1])
        XCTAssertTrue(d.sharps)
        XCTAssertEqual(d.name(6), "F♯")
        XCTAssertEqual(Scale.of("C")!.notes, [0, 2, 4, 5, 7, 9, 11])
        XCTAssertNil(Scale.of("H"))
    }

    // MARK: meter, clipboard

    func testLevelMeter() {
        XCTAssertEqual(LevelMeter.scale(0), 0)
        XCTAssertEqual(LevelMeter.scale(1), 1)
        XCTAssertEqual(LevelMeter.scale(2), 1)                       // clipped
        XCTAssertEqual(LevelMeter.scale(0.001), 0)                   // -60 dB, under the floor
        XCTAssertEqual(LevelMeter.scale(pow(10, -27 / 20)), 0.5, accuracy: 0.001)   // -27 dB = half
        XCTAssertEqual(LevelMeter.lit(0.5, count: 12), 6)
        XCTAssertEqual(LevelMeter.lit(-1, count: 12), 0)
        XCTAssertEqual(LevelMeter.lit(9, count: 12), 12)
    }

    func testClipboardLink() {
        XCTAssertEqual(Clipboard.link("  https://youtu.be/abc\n"), "https://youtu.be/abc")
        XCTAssertEqual(Clipboard.link("http://www.youtube.com/watch?v=x"), "http://www.youtube.com/watch?v=x")
        XCTAssertNil(Clipboard.link("youtube.com/watch?v=x"))
        XCTAssertNil(Clipboard.link("look at https://youtu.be/abc"))
        XCTAssertNil(Clipboard.link("file:///x.mp3"))
        XCTAssertNil(Clipboard.link(nil))
        XCTAssertEqual(PocketText.shortLink("https://www.youtube.com/watch?v=x"), "youtube.com/watch?v=x")
    }

    // MARK: state

    func testStateFromAReading() {
        var s = PocketState()
        s.readout = .result(result(), page: nil, download: true)
        XCTAssertEqual(s.lamp, .locked)
        XCTAssertEqual(s.confidence, 0.85)
        XCTAssertEqual(s.scale?.tonic, 3)
        XCTAssertEqual(s.lampWord, "LOCKED")
        XCTAssertTrue(s.canSend)
        XCTAssertTrue(s.canAutoTune)
        s.readout = .result(result([("Cm", 41), ("Eb", 22)], locked: false), page: nil, download: false)
        XCTAssertEqual(s.lamp, .unsure)
        s.readout = .listening(status: "LISTENING")
        XCTAssertEqual(s.lamp, .listening)
        XCTAssertNil(s.confidence)
        XCTAssertFalse(s.canSend)
        s.readout = .idle
        XCTAssertNil(s.lamp)
    }

    func testDownloadLit() {
        var s = PocketState()
        XCTAssertFalse(s.downloadLit)
        s.url = "https://youtu.be/x"
        XCTAssertTrue(s.downloadLit)
        s.busy = true
        XCTAssertFalse(s.downloadLit)
        s.busy = false
        s.needsLogin = true
        XCTAssertFalse(s.downloadLit)
        // an empty field with a link on the clipboard: DOWNLOAD takes the clipboard's link
        var c = PocketState()
        c.clipboardLink = "https://youtu.be/y"
        XCTAssertTrue(c.clipboardReady)
        c.url = "https://youtu.be/x"
        XCTAssertFalse(c.clipboardReady)
    }

    func testShownFollowsPagerAndListen() {
        let a = result(), b = result([("Am", 80)])
        var p = Pager()
        p.reset(count: 2)
        XCTAssertEqual(PocketState.shown(.analyzed([a, b]), live: .off, page: p), b)
        p.previous()
        XCTAssertEqual(PocketState.shown(.analyzed([a, b]), live: .off, page: p), a)
        XCTAssertEqual(PocketState.shown(.done(a), live: .reading(b), page: p), b)
        XCTAssertNil(PocketState.shown(.idle, live: .listening, page: p))
    }

    /// ONE pick of the file reading (ViewState.fileReading) for the popover, the LCD, the menu bar and Rename:
    /// the finished download, or the analysed file paged to, clamped at both ends.
    func testFileReadingIsPickedOnceAndClamped() {
        let a = result(), b = result([("Am", 80)])
        XCTAssertEqual(ViewState.done(a).fileReading(page: 5)?.result, a)
        XCTAssertNil(ViewState.done(a).fileReading(page: 5)?.index, "a download has no page")
        XCTAssertEqual(ViewState.analyzed([a, b]).fileReading(page: 9)?.result, b)
        XCTAssertEqual(ViewState.analyzed([a, b]).fileReading(page: -3)?.result, a)
        XCTAssertEqual(ViewState.analyzed([a, b]).fileReading(page: -3)?.index, 0)
        XCTAssertNil(ViewState.analyzed([]).fileReading(page: 0))
        XCTAssertNil(ViewState.idle.fileReading(page: 0))
        // the LCD's readout used to clamp only the top: a negative page now reads the first file there too
        var p = Pager()
        p.reset(count: 2)
        let readout = Faceplate.readout(.analyzed([a, b]), live: .off, liveSource: "", page: p, factor: .one,
                                        lastAction: .analyze, note: nil, reference: 440, onCycleTempo: nil)
        guard case .result(let shown, _, false, _, _) = readout else { return XCTFail("\(readout)") }
        XCTAssertEqual(shown, b.respelled())
    }

    func testIdleStatusItemShowsNoOldReading() {
        let m = MenuBarReadout.of(.idle, page: 0, factor: .one)
        XCTAssertEqual(m, .idle)
        XCTAssertNil(m.text)
    }

    func testSharedReadoutMatchesWindow() {
        var p = Pager()
        p.reset(count: 1)
        let r = Faceplate.readout(.done(result(cents: 12)), live: .off, liveSource: "", page: p, factor: .double,
                                  lastAction: .download, note: nil, reference: 440, onCycleTempo: nil)
        guard case .result(_, _, true, _, let o) = r else { return XCTFail() }
        XCTAssertEqual(o.factor, .double)
        XCTAssertEqual(o.tuning, TuningMeter(cents: 12, reference: 440))
        guard case .listening = Faceplate.readout(.done(result()), live: .listening, liveSource: "Mic", page: p,
                                                  factor: .one, lastAction: .download, note: nil, reference: 440,
                                                  onCycleTempo: nil) else { return XCTFail() }
    }

    func testKeyImageAndGlyph() {
        let img = MenuBarImage.key(palette: Palette())
        XCTAssertEqual(img.size.height, 12)
        XCTAssertFalse(img.isTemplate)
        XCTAssertFalse(KeyGlyphShape().path(in: CGRect(x: 0, y: 0, width: 22, height: 12)).isEmpty)
    }

    func testPocketOnlyTipsAreTheDropZoneAndOpenBeatKey() {
        let section = HelpText.sections.first { $0.title == "Menu bar pocket only" }
        XCTAssertEqual(section?.tips, [HelpText.dropZone, HelpText.openWindow])
        for t in [HelpText.dropZone, HelpText.openWindow] {
            XCTAssertLessThanOrEqual(t.body.count, HelpTip.maxBody, t.title)
            XCTAssertFalse(t.body.uppercased().contains(t.title), "\(t.title): the tip repeats the legend")
        }
        // the drop zone's click is Analyze a File…: its tip shows that Quick Key (when it has one)
        let k = HelpText.keys("analyzeFile")
        if !k.isEmpty { XCTAssertTrue(HelpText.dropZone.body.hasSuffix("(\(k))"), HelpText.dropZone.body) }
        XCTAssertFalse(HelpText.all.contains { ["QUIT", "WINDOW", "ANALYZE FILE"].contains($0.title) })
    }

    // MARK: offscreen renders (swift test --filter PocketTests/testRender)

    @MainActor
    func testRenderPopoverStates() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        Pocket.snapshot = true
        defer { Pocket.snapshot = false }
        let out = try SnapshotOutput.folder(for: self)

        var idle = PocketState()
        idle.source = "System Audio"
        idle.clipboardLink = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        idle.daw = "Pro Tools"

        var working = idle
        working.readout = .working(stage: "downloading", download: true)
        working.busy = true
        working.url = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        working.clipboardLink = nil

        var listening = idle
        listening.readout = .listening(status: "LISTENING · SYSTEM AUDIO")
        listening.listening = true
        listening.level = 0.62
        listening.clipboardLink = nil
        listening.newSongKeys = "⌃⌥⌘R"

        var unsure = listening
        let u = Result(file: LiveSession.songFile(1), name: "LIVE", bpm: "93.0",
                       keys: [("Cm", 48), ("Eb", 31), ("Gm", 14)], bpmExact: 92.97)
        unsure.readout = .result(u, page: nil, download: false, options: ResultOptions(
            factor: .one, tuning: nil, onCycleTempo: {}, live: (.unsure, "UNSURE · Cm 48 · Eb 31 · Gm 14", "System Audio")))
        unsure.level = 0.78

        var locked = idle
        let l = result([("Ebm", 86), ("F#", 9), ("Bbm", 5)], exact: 128.04, cents: 12)
        locked.readout = .result(l, page: nil, download: true, options: ResultOptions(
            factor: .one, tuning: Tuning.meter(12, reference: 440), onCycleTempo: {}))
        locked.clipboardLink = nil

        let hc = locked   // drawn with High Contrast (the palette below)

        var failed = idle
        failed.readout = .error("That video is private or was removed.", download: true)
        failed.url = "https://youtu.be/xxxxxxxxxxx"

        // live, locked and HELD (the caption and the lit HOLD key)
        var held = listening
        let h = Result(file: LiveSession.songFile(1), name: "LIVE", bpm: "128.0",
                       keys: [("Ebm", 86), ("F#", 9), ("Bbm", 5)], bpmExact: 128.04)
        held.readout = .result(h, page: nil, download: false, options: ResultOptions(
            factor: .one, tuning: nil, onCycleTempo: {}, live: (.locked, "HELD · LOCKED 86%", "System Audio")))
        held.held = true
        held.holdKeys = "⌃⌥⌘H"
        held.level = 0.7

        // J 2026-11-09 03:42: the reading he looked at, and a long one
        var ab = locked
        ab.readout = .result(result([("Ab", 85), ("Db", 9), ("Fm", 2)], exact: 139.02, cents: 0), page: nil,
                             download: true, options: ResultOptions(factor: .one, tuning: Tuning.meter(0, reference: 440),
                                                                    onCycleTempo: {}))
        var long = locked
        long.readout = .result(result([("C#m", 64), ("G#m", 18), ("Ebm", 9)], exact: 188.88, cents: 0), page: nil,
                               download: true, options: ResultOptions(factor: .one, tuning: Tuning.meter(0, reference: 440),
                                                                      onCycleTempo: {}))

        // Beat Key › Run Doctor could not fix it: the header says FAILED, as the window's rail does
        var doctorFailed = idle
        doctorFailed.readout = .doctor(DoctorReport(outcome: .failed, title: "DOWNLOADS BROKEN",
                                                    line: "Reinstall Beat Key from the website"))

        // option C's drop zone lit: a file hovers over the pocket
        var dropping = locked
        dropping.dropTargeted = true

        let states: [(String, PocketState)] = [("idle", idle), ("downloading", working), ("listening", listening),
                                               ("unsure", unsure), ("locked", locked), ("high-contrast", hc),
                                               ("error", failed), ("held", held),
                                               ("ab", ab), ("long", long), ("doctor-failed", doctorFailed),
                                               ("drop-targeted", dropping)]
        for (name, s) in states {
            let view = PocketView(state: s)
                .environment(\.palette, Palette(highContrast: name == "high-contrast"))
                .environment(\.colorScheme, .dark)
            let r = ImageRenderer(content: view)
            r.scale = 2
            guard let cg = r.cgImage else { return XCTFail("no image for \(name)") }
            let rep = NSBitmapImageRep(cgImage: cg)
            let png = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
            try png.write(to: out.appendingPathComponent("popover-\(name).png"))
        }
    }
}
