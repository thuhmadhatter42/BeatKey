import AppKit
import SwiftUI
import XCTest
@testable import BeatKey

final class FaceplateTests: XCTestCase {
    // design pass 2026-11-09 (F1, F2, F4, F5): a small set of intentional tokens
    func testDesignTokensStayASmallReadableSet() {
        XCTAssertLessThanOrEqual(Theme.T.all.count, 7)
        XCTAssertEqual(Set(Theme.T.all).count, Theme.T.all.count)
        XCTAssertGreaterThanOrEqual(Theme.T.all.min()!, 10)            // nothing under the macOS floor
        XCTAssertEqual(Theme.T.all, Theme.T.all.sorted(by: >))
        XCTAssertEqual(Theme.A.alphas.count, 5)
        XCTAssertGreaterThanOrEqual(Theme.A.alphas[2], 0.6)            // A3, the floor for any text
        XCTAssertEqual(Theme.A.alphas, Theme.A.alphas.sorted(by: >))
        XCTAssertEqual([Theme.H.lg, Theme.H.md, Theme.H.sm, Theme.H.xs], [Theme.H.lg, Theme.H.md, Theme.H.sm, Theme.H.xs].sorted(by: >))
        XCTAssertEqual([Theme.R.plate, Theme.R.well, Theme.R.cap], [Theme.R.plate, Theme.R.well, Theme.R.cap].sorted(by: >))
        for s in [Theme.S.xs, Theme.S.s, Theme.S.m, Theme.S.l, Theme.S.xl, Theme.S.xxl] {
            XCTAssertEqual(s.truncatingRemainder(dividingBy: 4), 0)    // the 4/8 grid
        }
    }

    func testLegendsFitTheirCaps() {
        let label = NSFont(name: "HelveticaNeue-Bold", size: Theme.T.labelSize)!
        func width(_ s: String) -> CGFloat {
            (s as NSString).size(withAttributes: [.font: label, .kern: Theme.T.labelTracking]).width
        }
        let app = (FaceplateFace.frontWidth(.app) - FaceplateFace.padding * 2 - FaceplateFace.gap * 2) / 3 - 4
        let bar = (FaceplateFace.frontWidth(.bar) - FaceplateFace.padding * 2 - FaceplateFace.gap) / 2 - Theme.S.xs * 2
        for s in ["SEND TO PRO TOOLS", "SEND TO AUTO-TUNE", "SEND TO LOGIC PRO", "EXPORT MIDI"] {
            XCTAssertLessThanOrEqual(width(s), app, s)
            XCTAssertLessThanOrEqual(width(s), bar, s)
        }
        XCTAssertLessThanOrEqual(width("PASTE + DOWNLOAD"), FaceplateFace.capWidth - Theme.S.xs * 2)
    }

    // J 2026-11-09: "put that line in the middle of the tuning in the center" (of the panel)
    // J 2026-11-09 03:42: "the certainty percent ... is closer to the next key than to the key it's
    // talking about". Each percent sits nearer its own name than the next group, with room to spare.
    func testTopKeysPercentSitsWithItsOwnKey() {
        let window = FaceplateFace.frontWidth(.app) - (FaceplateFace.padding + LCD.padding) * 2
        let pocket = FaceplateFace.frontWidth(.bar) - (FaceplateFace.padding + LCD.padding) * 2
        let readings: [[(String, Int)]] = [[("Ab", 85), ("Db", 9), ("Fm", 2)],
                                           [("C#m", 64), ("G#m", 18), ("Ebm", 9)],
                                           [("Ebm", 100), ("Gb", 100), ("Bbm", 100)]]
        for w in [window, pocket] {
            for r in readings {
                let g = TopKeys.gaps(width: w, keys: r)
                XCTAssertEqual(g.count, 3)
                for (i, x) in g.enumerated() {
                    XCTAssertEqual(x.own, TopKeys.percentGap)
                    if i < 2 {
                        let next = try! XCTUnwrap(x.next)
                        // the next group is at least twice as far as its own name (proximity)
                        XCTAssertGreaterThanOrEqual(next, x.own * 2, "\(r[i].0) at width \(w)")
                    } else {
                        XCTAssertNil(x.next)
                    }
                }
            }
        }
        XCTAssertGreaterThanOrEqual(TopKeys.groupGap, (TopKeys.rankGap + TopKeys.percentGap) * 2)
    }

    func testTuningReadingFitsItsColumn() {
        let caption = NSFont(name: "HelveticaNeue-Medium", size: Theme.T.captionSize)!
        let reading = TuningMeter(cents: -49.96, reference: 445).text
        XCTAssertLessThanOrEqual((reading as NSString).size(withAttributes: [.font: caption]).width,
                                 TuningMeterRow.textWidth, reading)
    }

    func testLitNeedsALinkAndIdle() {
        XCTAssertFalse(Faceplate.isLit("", busy: false))
        XCTAssertFalse(Faceplate.isLit("youtube.com/watch?v=x", busy: false))
        XCTAssertTrue(Faceplate.isLit("https://youtu.be/x", busy: false))
        XCTAssertTrue(Faceplate.isLit("  HTTP://youtu.be/x\n", busy: false))
        XCTAssertFalse(Faceplate.isLit("https://youtu.be/x", busy: true))
    }

    func testTempoPeriod() {
        XCTAssertEqual(Faceplate.tempoPeriod("120.0")!, 0.5, accuracy: 1e-9)
        XCTAssertEqual(Faceplate.tempoPeriod("142.0")!, 60 / 142.0, accuracy: 1e-9)
        XCTAssertNil(Faceplate.tempoPeriod(nil))
        XCTAssertNil(Faceplate.tempoPeriod("0"))
        XCTAssertNil(Faceplate.tempoPeriod("-5"))
        XCTAssertNil(Faceplate.tempoPeriod("abc"))
    }

    func testPagerOpensOnLastAndClamps() {
        var p = Pager()
        XCTAssertNil(p.caption)
        p.reset(count: 1)
        XCTAssertNil(p.caption)          // one file: no "1 of N"
        p.reset(count: 3)
        XCTAssertEqual(p.index, 2)
        XCTAssertEqual(p.caption, "3 OF 3")
        p.next()
        XCTAssertEqual(p.index, 2)
        p.previous(); p.previous(); p.previous()
        XCTAssertEqual(p.index, 0)
        XCTAssertEqual(p.caption, "1 OF 3")
        p.reset(count: 0)
        XCTAssertEqual(p.index, 0)
    }

    func testStepsFollowTheStage() {
        let s = Faceplate.steps("analyzing").map { $0.1 }
        XCTAssertEqual(s, [.done, .on, .off])
        XCTAssertEqual(Faceplate.steps("downloading").map { $0.1 }, [.on, .off, .off])
        XCTAssertEqual(Faceplate.steps("renaming").map { $0.1 }, [.done, .done, .on])
    }

    func testErrorAndFileLine() {
        XCTAssertEqual(Faceplate.errorText("That video is private or was removed."),
                       "THAT VIDEO IS PRIVATE OR WAS REMOVED")
        let r = Result(file: URL(fileURLWithPath: "/Users/x/Downloads/a (90.0 BPM Am).mp3"),
                       name: "a (90.0 BPM Am).mp3", bpm: "90.0", keys: [])
        // your file in its own case (design pass F6), not a tracked caps label
        XCTAssertEqual(Faceplate.fileLine(r), "a (90.0 BPM Am).mp3 · Downloads")
        XCTAssertEqual(Faceplate.fileParts(r).name, "a (90.0 BPM Am).mp3")
        XCTAssertEqual(Faceplate.fileParts(r).folder, "Downloads")
    }

    func testDropKeepsOnlyAudioFiles() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("beatkey-drop-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let names = ["a.wav", "b.pdf", "c.MP3", "d.aiff", "e.txt", "f.opus"]
        for n in names { fm.createFile(atPath: dir.appendingPathComponent(n).path, contents: Data([0])) }
        let folder = dir.appendingPathComponent("beats.wav")      // a folder named like audio
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let missing = dir.appendingPathComponent("gone.mp3")
        let input = names.map { dir.appendingPathComponent($0) } + [folder, missing,
                    URL(string: "https://example.com/x.mp3")!]
        let kept = Faceplate.audioFiles(input).map { $0.lastPathComponent }
        XCTAssertEqual(kept, ["a.wav", "c.MP3", "d.aiff", "f.opus"])   // opus via UTType .audio
        XCTAssertEqual(Faceplate.audioFiles([folder, dir.appendingPathComponent("b.pdf")]), [])
    }

    func testDropAcceptsEveryContainerBeatKeyReads() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("beatkey-formats-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let names = ["a.flac", "b.OGG", "c.caf", "d.m4a", "e.aac", "f.mp4", "g.m4v", "h.MOV", "i.mid", "j.midi",
                     "k.mp3", "l.wav", "m.aif", "n.aiff", "o.mkv", "p.zip", "q.png"]
        for n in names { fm.createFile(atPath: dir.appendingPathComponent(n).path, contents: Data([0])) }
        let kept = Faceplate.audioFiles(names.map { dir.appendingPathComponent($0) }).map { $0.lastPathComponent }
        XCTAssertEqual(kept, Array(names.prefix(14)))
    }

    func testTextureBundleCandidatesNeverNeedBundleModule() {
        let c = Textures.bundleCandidates()
        XCTAssertFalse(c.isEmpty)
        XCTAssertTrue(c.allSatisfy { $0.lastPathComponent == "BeatKey_BeatKey.bundle" })
    }

    func testRuntimeRootOverride() {
        let rt = Runtime.appDefault(env: ["BEATKEY_RUNTIME_ROOT": "/tmp/rt"])
        XCTAssertEqual(rt.root.path, "/tmp/rt")
        XCTAssertNotEqual(Runtime.appDefault(env: [:]).root.path, "/tmp/rt")
        // the downloads folder override is read by the app itself (Doctor.downloadsFolder), not passed to yt-dlp
        XCTAssertEqual(Doctor.downloadsFolder(env: ["BEATKEY_DOWNLOADS": "/tmp/dl"]).path, "/tmp/dl")
        XCTAssertEqual(Downloader.appDefault(rt, env: ["BEATKEY_DOWNLOADS": "/tmp/dl"]).downloads.path, "/tmp/dl")
        XCTAssertEqual(Set(rt.environment.keys), ["PATH", "HOME"], "yt-dlp gets PATH and HOME only")
        XCTAssertNil(Downloader.appDefault(rt, env: ["BEATKEY_DOWNLOADS": "/tmp/dl"]).environment["BEATKEY_DOWNLOADS"])
    }
}
