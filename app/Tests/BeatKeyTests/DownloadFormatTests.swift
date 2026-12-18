import Foundation
import XCTest
@testable import BeatKey

final class DownloadFormatTests: XCTestCase {
    var tmp: URL!

    override func setUpWithError() throws {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("beatkey-fmt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: tmp) }

    private func defaults() -> UserDefaults {
        let n = TestPrefs.name("download-format-")
        let d = UserDefaults(suiteName: n)!
        d.removePersistentDomain(forName: n)
        return d
    }

    func testMp3IsTheDefaultAndOnlyKnownValuesStick() {
        let d = defaults()
        XCTAssertEqual(DownloadFormatSettings(defaults: d).format, .mp3)
        d.set("flac", forKey: DownloadFormatSettings.key)
        XCTAssertEqual(DownloadFormatSettings(defaults: d).format, .mp3)
    }

    func testTheChoiceIsStoredOnceAndReadByEveryReader() {
        let d = defaults()
        let s = DownloadFormatSettings(defaults: d)
        s.set(.wav, from: "test")
        XCTAssertEqual(DownloadFormatSettings.saved(defaults: d), .wav)
        XCTAssertEqual(DownloadFormatSettings(defaults: d).format, .wav)
        XCTAssertEqual(d.string(forKey: DownloadFormatSettings.key), "wav")
    }

    func testFourFormatsWithTheirExtensions() {
        XCTAssertEqual(DownloadFormat.allCases.map { $0.ext }, ["mp3", "wav", "m4a", "aiff"])
    }

    private let opus = AudioSource(codec: "opus", sampleRate: 48000, channels: 2)
    private let aac = AudioSource(codec: "aac", sampleRate: 44100, channels: 2)

    private func convertArgs(_ f: DownloadFormat, _ s: AudioSource, cover: URL? = nil) -> [String] {
        AudioArgs.convert(input: URL(fileURLWithPath: "/in.webm"), source: s, format: f, tags: AudioTags(title: "T", artist: "A"),
                          cover: cover, output: URL(fileURLWithPath: "/out." + f.ext))
    }

    func testMp3KeepsTodaysSettings() {
        let a = convertArgs(.mp3, opus)
        XCTAssertTrue(a.joined(separator: " ").contains("-c:a libmp3lame -q:a 0"))
    }

    func testWavAndAiffAre24BitAtTheSourceRate() {
        let w = convertArgs(.wav, opus), i = convertArgs(.aiff, opus)
        XCTAssertTrue(w.joined(separator: " ").contains("-c:a pcm_s24le"))
        XCTAssertTrue(i.joined(separator: " ").contains("-c:a pcm_s24be"))
        for a in [w, i] { XCTAssertFalse(a.contains("-ar"), "the source rate is kept") }
    }

    func testM4aCopiesAacAndEncodesAnythingElseOnce() {
        let copy = convertArgs(.m4a, aac).joined(separator: " ")
        XCTAssertTrue(copy.contains("-c:a copy"), copy)
        XCTAssertFalse(copy.contains("-b:a"))
        let enc = convertArgs(.m4a, opus).joined(separator: " ")
        XCTAssertTrue(enc.contains("-c:a aac -b:a 256k"), enc)
        XCTAssertTrue(copy.contains("-movflags +faststart") && enc.contains("-movflags +faststart"))
    }

    func testCoverGoesInWhereTheContainerTakesIt() {
        let c = URL(fileURLWithPath: "/c.jpg")
        for f in DownloadFormat.allCases {
            let a = convertArgs(f, opus, cover: c)
            XCTAssertEqual(a.contains("attached_pic"), f.carriesCover, f.ext)
        }
    }

    func testBpmAndKeyTagsPerContainer() {
        let t = AudioTags(title: "T", artist: "A", bpm: "141.6", key: "Cm")
        XCTAssertTrue(AudioArgs.metadata(.mp3, t).joined(separator: " ").contains("TBPM=142"))
        XCTAssertTrue(AudioArgs.metadata(.aiff, t).joined(separator: " ").contains("TKEY=Cm"))
        for f in [DownloadFormat.wav, .m4a] {
            let m = AudioArgs.metadata(f, t).joined(separator: " ")
            XCTAssertTrue(m.contains("comment=142 BPM Cm"), m)
            XCTAssertFalse(m.contains("TBPM"))
        }
    }

    func testProbeJsonIsParsedAndGarbageIsRefused() {
        let j = #"{"streams":[{"codec_name":"opus","sample_rate":"48000","channels":2}]}"#
        XCTAssertEqual(AudioArgs.parseProbe(j), AudioSource(codec: "opus", sampleRate: 48000, channels: 2))
        XCTAssertNil(AudioArgs.parseProbe("{}"))
        XCTAssertNil(AudioArgs.parseProbe("nope"))
    }

    // MARK: the downloader around the converter

    private func downloaderFixture(format: DownloadFormat, converter: AudioConverting, ext: String = "webm") throws -> (Downloader, URL, URL) {
        let dl = tmp.appendingPathComponent("dl")
        try FileManager.default.createDirectory(at: dl, withIntermediateDirectories: true)
        let audio = tmp.appendingPathComponent("a.bin")
        FileManager.default.createFile(atPath: audio.path, contents: Data("x".utf8))
        let argv = tmp.appendingPathComponent("argv.log")
        let d = Downloader(ytdlp: DownloaderTests.stub, deno: nil, downloads: dl,
                           environment: ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "STUB_MODE": "ok", "STUB_EXT": ext,
                                         "STUB_AUDIO": audio.path, "STUB_STATE": tmp.path, "STUB_ARGV_LOG": argv.path],
                           converter: converter, format: format, logDir: tmp.appendingPathComponent("logs"))
        return (d, dl, argv)
    }

    func testYtDlpIsAskedForTheBestStreamAndNeverToTranscode() throws {
        let (d, _, argv) = try downloaderFixture(format: .wav, converter: CopyConverter())
        _ = d.download("https://example.com/v", cookiesFile: nil)
        let calls = ((try? String(contentsOf: argv, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        let dlCall = try XCTUnwrap(calls.last)
        XCTAssertTrue(dlCall.contains("-f bestaudio/best"), dlCall)
        XCTAssertFalse(dlCall.contains("--extract-audio") || dlCall.contains("--audio-format"), dlCall)
    }

    func testEachFormatLandsUnderItsExtensionAndTheSourceIsGone() throws {
        for f in DownloadFormat.allCases {
            let (d, dl, _) = try downloaderFixture(format: f, converter: CopyConverter())
            guard case .downloaded(let file) = d.download("https://example.com/v", cookiesFile: nil) else { return XCTFail(f.ext) }
            XCTAssertEqual(file, dl.appendingPathComponent("Test Beat.\(f.ext)"))
            let left = try FileManager.default.contentsOfDirectory(atPath: dl.path)
            XCTAssertEqual(left, ["Test Beat.\(f.ext)"], "the source file is removed: \(left)")
            try? FileManager.default.removeItem(at: dl)
        }
    }

    func testAConversionFailureIsALcdSentenceAndAnErrorLine() throws {
        let (d, dl, _) = try downloaderFixture(format: .wav, converter: FailingConverter())
        guard case .failed(let m) = d.download("https://example.com/v", cookiesFile: nil) else { return XCTFail() }
        XCTAssertEqual(m, AudioConverter.convertMessage(.wav))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dl.path), [], "no half-made file or source left")
    }

    // MARK: real ffmpeg

    private var bin: URL? { CoreFileTests.ffmpegDir }

    private func run(_ exe: String, _ args: [String]) throws -> String {
        let b = try XCTUnwrap(bin)
        return String(decoding: try FileReader.run(b.appendingPathComponent(exe), args), as: UTF8.self)
    }

    private func probe(_ f: URL) throws -> [String: Any] {
        let out = try run("ffprobe", ["-v", "error", "-show_entries", "stream=codec_name,codec_type,sample_rate,bits_per_raw_sample:format=duration:format_tags",
                                      "-of", "json", f.path])
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Any])
    }

    private func realConverter() throws -> AudioConverter {
        guard let b = bin else { throw XCTSkip("no ffmpeg (BEATKEY_PARITY_BIN)") }
        return AudioConverter(ffmpeg: b.appendingPathComponent("ffmpeg"), ffprobe: b.appendingPathComponent("ffprobe"),
                              environment: ["PATH": "/usr/bin:/bin"])
    }

    private func makeSource(codec: String, ext: String) throws -> URL {
        let src = tmp.appendingPathComponent("src.\(ext)")
        let rate = codec == "libopus" ? "48000" : "44100"
        _ = try run("ffmpeg", ["-v", "error", "-y", "-f", "lavfi", "-i", "sine=f=440:d=2:r=\(rate)", "-c:a", codec, src.path])
        return src
    }

    private func makeCover() throws -> URL {
        let c = tmp.appendingPathComponent("cover.jpg")
        _ = try run("ffmpeg", ["-v", "error", "-y", "-f", "lavfi", "-i", "color=c=red:s=64x64", "-frames:v", "1", c.path])
        return c
    }

    func testRealConversionOfAnOpusSourceToEveryFormat() throws {
        let conv = try realConverter()
        let src = try makeSource(codec: "libopus", ext: "webm")
        let cover = try makeCover()
        let want: [DownloadFormat: (String, String?)] = [.mp3: ("mp3", nil), .wav: ("pcm_s24le", "24"),
                                                         .m4a: ("aac", nil), .aiff: ("pcm_s24be", "24")]
        for f in DownloadFormat.allCases {
            let out = tmp.appendingPathComponent("out.\(f.ext)")
            XCTAssertNil(conv.convert(src, to: out, format: f, tags: AudioTags(title: "Song", artist: "Band"), cover: cover), f.ext)
            let p = try probe(out)
            let streams = try XCTUnwrap(p["streams"] as? [[String: Any]])
            let audio = try XCTUnwrap(streams.first { $0["codec_type"] as? String == "audio" })
            XCTAssertEqual(audio["codec_name"] as? String, want[f]!.0, f.ext)
            XCTAssertEqual(audio["sample_rate"] as? String, "48000", "\(f.ext) keeps the source rate")
            if let bits = want[f]!.1 { XCTAssertEqual(audio["bits_per_raw_sample"] as? String, bits, f.ext) }
            XCTAssertEqual(streams.contains { $0["codec_type"] as? String == "video" }, f.carriesCover, "\(f.ext) cover")
            let tags = ((p["format"] as? [String: Any])?["tags"] as? [String: String]) ?? [:]
            XCTAssertEqual(tags["title"], "Song", f.ext)
            XCTAssertEqual(tags["artist"], "Band", f.ext)
        }
    }

    func testAacSourceToM4aIsAStreamCopy() throws {
        let conv = try realConverter()
        let src = try makeSource(codec: "aac", ext: "m4a")
        let out = tmp.appendingPathComponent("out.m4a")
        XCTAssertNil(conv.convert(src, to: out, format: .m4a, tags: AudioTags(), cover: nil))
        let a = try probe(out), b = try probe(src)
        func rate(_ p: [String: Any]) -> String? { ((p["streams"] as? [[String: Any]])?.first)?["sample_rate"] as? String }
        XCTAssertEqual(rate(a), rate(b))
        XCTAssertEqual(try run("ffprobe", ["-v", "error", "-show_entries", "stream=codec_name", "-of", "csv=p=0", out.path]).trimmingCharacters(in: .whitespacesAndNewlines), "aac")
    }

    func testRetagAddsBpmAndKeyAndKeepsTheCover() throws {
        let conv = try realConverter()
        let src = try makeSource(codec: "libopus", ext: "webm")
        let cover = try makeCover()
        for f in [DownloadFormat.mp3, .m4a, .aiff, .wav] {
            let out = tmp.appendingPathComponent("tag.\(f.ext)")
            XCTAssertNil(conv.convert(src, to: out, format: f, tags: AudioTags(title: "Song", artist: "Band"), cover: cover))
            XCTAssertTrue(conv.retag(out, format: f, tags: AudioTags(bpm: "120.0", key: "Am")), f.ext)
            let p = try probe(out)
            let tags = ((p["format"] as? [String: Any])?["tags"] as? [String: String]) ?? [:]
            XCTAssertEqual(tags["title"], "Song", f.ext)
            if f.hasBpmKeyFrames { XCTAssertEqual(tags["TBPM"], "120", f.ext); XCTAssertEqual(tags["TKEY"], "Am", f.ext) }
            else { XCTAssertEqual(tags["comment"], "120 BPM Am", f.ext) }
            let streams = try XCTUnwrap(p["streams"] as? [[String: Any]])
            XCTAssertEqual(streams.contains { $0["codec_type"] as? String == "video" }, f.carriesCover, "\(f.ext) cover kept")
            let left = try FileManager.default.contentsOfDirectory(atPath: tmp.path).filter { $0.contains("tagging") }
            XCTAssertEqual(left, [])
        }
    }

    func testABrokenSourceIsRefusedWithAnErrorLine() throws {
        let conv = try realConverter()
        let bad = tmp.appendingPathComponent("bad.webm")
        try Data("not audio".utf8).write(to: bad)
        let out = tmp.appendingPathComponent("bad.wav")
        XCTAssertEqual(conv.convert(bad, to: out, format: .wav, tags: AudioTags(), cover: nil), AudioConverter.probeMessage)
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    func testEndToEndAgainstYouTube() throws {
        let env = ProcessInfo.processInfo.environment
        guard let link = env["BEATKEY_E2E_URL"], let out = env["BEATKEY_E2E_OUT"], let b = bin else { throw XCTSkip("set BEATKEY_E2E_URL and BEATKEY_E2E_OUT") }
        let ytdlp = URL(fileURLWithPath: env["BEATKEY_E2E_YTDLP"] ?? b.appendingPathComponent("yt-dlp").path)
        let deno = b.appendingPathComponent("deno")
        let conv = AudioConverter(ffmpeg: b.appendingPathComponent("ffmpeg"), ffprobe: b.appendingPathComponent("ffprobe"),
                                  environment: ["PATH": "\(b.path):/usr/bin:/bin", "HOME": NSHomeDirectory()])
        for f in DownloadFormat.allCases {
            let dir = URL(fileURLWithPath: out).appendingPathComponent(f.ext)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let d = Downloader(ytdlp: ytdlp, deno: FileManager.default.isExecutableFile(atPath: deno.path) ? deno : nil, downloads: dir,
                               environment: ["PATH": "\(b.path):/usr/bin:/bin", "HOME": NSHomeDirectory()],
                               converter: conv, format: f, logDir: dir)
            guard case .downloaded(let file) = d.download(link, cookiesFile: nil) else { return XCTFail("\(f.ext) did not download") }
            XCTAssertEqual(file.pathExtension, f.ext)
            print("E2E \(f.ext) \(file.path)")
        }
    }
}
