import XCTest
@testable import BeatKey

final class FakeHTTP: ToolHTTP {
    var files: [String: Data] = [:]
    var latest = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/tag/2026.12.12")!
    var failure: ToolFetchError?
    var requested: [String] = []

    func location(of url: URL) throws -> URL {
        requested.append(url.absoluteString)
        if let f = failure { throw f }
        return latest
    }

    func get(_ url: URL, progress: @escaping (Double) -> Void) throws -> Data {
        requested.append(url.absoluteString)
        if let f = failure { throw f }
        guard let d = files[url.absoluteString] else { throw ToolFetchError.network("HTTP 404 for \(url.absoluteString)") }
        progress(0.5)
        progress(1)
        return d
    }
}

final class DownloadToolsTests: XCTestCase {
    var tmp: URL!
    var rt: Runtime!
    var logged: [String] = []
    let tag = "2026.12.12"
    let binary = Data("#!/bin/sh\necho 2026.12.12\n".utf8)

    override func setUp() {
        tmp = FileManager.default.temporaryDirectory.appendingPathComponent("beatkey-tools-\(UUID().uuidString)")
        rt = Runtime(root: tmp.appendingPathComponent("runtime"), arch: "arm64",
                     support: tmp.appendingPathComponent("support"), osMajor: 14)
        logged = []
        AppLog.sink = { [weak self] l in self?.logged.append(l) }
    }

    override func tearDown() {
        AppLog.sink = nil
        try? FileManager.default.removeItem(at: tmp)
    }

    var appDir: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

    func ytdlpRelease(sha: String) -> FakeHTTP {
        let h = FakeHTTP()
        let sums = "\(String(repeating: "a", count: 64))  yt-dlp\n\(sha)  yt-dlp_macos\n\(String(repeating: "b", count: 64))  yt-dlp_macos.zip\n"
        h.files[ToolRelease.ytdlpFile(tag: tag, "SHA2-256SUMS").absoluteString] = Data(sums.utf8)
        h.files[ToolRelease.ytdlpFile(tag: tag, "yt-dlp_macos").absoluteString] = binary
        return h
    }

    // MARK: the shipped app

    func testShippedRuntimeHasNoYtDlpOrDeno() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/bash")
        p.arguments = [appDir.appendingPathComponent("runtime.sh").path, "list"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        let files = text.split(whereSeparator: \.isNewline).map(String.init)
        XCTAssertEqual(files, ["arm64/bin/ffmpeg", "arm64/bin/ffprobe", "arm64/bin-legacy/ffmpeg", "arm64/bin-legacy/ffprobe",
                               "x86_64/bin/ffmpeg", "x86_64/bin/ffprobe"])
        let script = try String(contentsOf: appDir.appendingPathComponent("runtime.sh"), encoding: .utf8).lowercased()
        XCTAssertFalse(script.contains("yt-dlp") || script.contains("deno"))
        let build = try String(contentsOf: appDir.appendingPathComponent("build.sh"), encoding: .utf8)
        XCTAssertTrue(build.contains("Beat Key must not ship yt-dlp or deno"))
        for gone in ["entitlements-ytdlp.plist", "entitlements-deno.plist"] {
            XCTAssertFalse(FileManager.default.fileExists(atPath: appDir.appendingPathComponent(gone).path), gone)
        }
    }

    func testFetchedToolsAreNotQuarantined() throws {
        let plist = try XCTUnwrap(NSDictionary(contentsOf: appDir.appendingPathComponent("Info.plist")))
        XCTAssertNil(plist["LSFileQuarantineEnabled"])
    }

    func testPresenceIsTheAppSupportCopyOnly() throws {
        XCTAssertEqual(rt.missingTools, [.ytdlp, .deno])
        XCTAssertNil(rt.jsRuntime)
        try FileManager.default.createDirectory(at: rt.supportBin, withIntermediateDirectories: true)
        for t in DownloadTool.allCases {
            try binary.write(to: rt.path(t))
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: rt.path(t).path)
        }
        XCTAssertEqual(rt.missingTools, [])
        XCTAssertEqual(rt.jsRuntime, rt.deno)
        let d = Downloader.appDefault(rt, env: [:])
        XCTAssertEqual(d.ytdlp, rt.ytdlp)
        XCTAssertEqual(d.deno, rt.deno)
    }

    // MARK: the prompt

    func testPromptTextNeverSaysYouTube() {
        for missing in [[DownloadTool.ytdlp], [.ytdlp, .deno], [.deno]] {
            let all = [ToolsPrompt.title, ToolsPrompt.text(missing), ToolsPrompt.getIt, ToolsPrompt.notNow].joined(separator: " ")
            XCTAssertFalse(all.lowercased().contains("youtube"), all)
            XCTAssertTrue(ToolsPrompt.text(missing).contains("GitHub"))
        }
        XCTAssertEqual(ToolsPrompt.text([.ytdlp]),
                       "Beat Key uses the free yt-dlp tool to download from links. Get it from its GitHub page? Only download audio you own or have permission to use.")
    }

    func gate(missing: @escaping () -> [DownloadTool], asks: @escaping () -> Bool,
              fetch: @escaping ([DownloadTool], @escaping (String) -> Void) throws -> Void) -> DownloadToolsGate {
        DownloadToolsGate(missing: missing, ask: { _ in asks() }, fetch: fetch)
    }

    func wait(_ until: () -> Bool) {
        let deadline = Date().addingTimeInterval(5)
        while !until() && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    func testPromptShownOnceThenNeverAgain() {
        var installed = false
        var asked = 0, fetched = 0
        let hold = DispatchSemaphore(value: 0)
        let g = gate(missing: { installed ? [] : [.ytdlp, .deno] }, asks: { asked += 1; return true },
                     fetch: { tools, progress in
                         XCTAssertEqual(tools, [.ytdlp, .deno])
                         fetched += 1
                         progress(ToolFetcher.stage(.ytdlp, percent: 50))
                         hold.wait()
                         installed = true
                     })
        var outcomes: [DownloadToolsGate.Outcome] = []
        var stages: [String] = []
        g.ensure(progress: { stages.append($0) }, done: { outcomes.append($0) })
        g.ensure(progress: { _ in }, done: { outcomes.append($0) })
        XCTAssertEqual(asked, 1)
        hold.signal()
        wait { outcomes.count == 2 }
        XCTAssertEqual(outcomes, [.ready, .ready])
        XCTAssertEqual(fetched, 1)
        XCTAssertEqual(stages, ["getting yt-dlp", "getting yt-dlp · 50%"])
        g.ensure(progress: { _ in }, done: { outcomes.append($0) })
        XCTAssertEqual(outcomes.last, .ready)
        XCTAssertEqual(asked, 1)
    }

    func testNotNowFetchesNothingAndLeavesTheEngineAlone() {
        var fetched = 0
        let g = gate(missing: { [.ytdlp] }, asks: { false }, fetch: { _, _ in fetched += 1 })
        var outcome: DownloadToolsGate.Outcome?
        g.ensure(progress: { _ in }, done: { outcome = $0 })
        XCTAssertEqual(outcome, .notNow)
        XCTAssertEqual(fetched, 0)
        XCTAssertTrue(logged.contains { $0.contains("download tools: Not now") })

        let f = FakeLauncher()
        let e = Engine(runtime: rt, jobs: f, tools: g)
        let shown = Result(file: URL(fileURLWithPath: "/x.mp3"), name: "x.mp3", bpm: "120.0", keys: [("Am", 90)])
        e.show(shown)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        e.download("https://a")
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(f.launches.count, 0)
        XCTAssertEqual(e.state, .analyzed([shown]))
        XCTAssertFalse(e.state.isBusy)
        e.analyze([URL(fileURLWithPath: "/y.mp3")])
        wait { !f.launches.isEmpty }
        XCTAssertEqual(f.launches.first?.dropFirst().first, "analyze")
    }

    func testGetItContinuesTheDownloadThatAsked() {
        var installed = false
        var asked = 0
        let g = gate(missing: { installed ? [] : [.ytdlp] }, asks: { asked += 1; return true },
                     fetch: { _, _ in installed = true })
        let f = FakeLauncher()
        let e = Engine(runtime: rt, jobs: f, tools: g)
        e.download("https://example.com/watch?v=1")
        XCTAssertTrue(e.state.isBusy)
        wait { !f.launches.isEmpty }
        XCTAssertEqual(f.launches.first, ["<jobs>", "download", "https://example.com/watch?v=1"])
        XCTAssertEqual(asked, 1)
    }

    func testFetchFailureIsShownPlainly() {
        let failure = ToolFetchFailure(tool: .ytdlp, error: .network("offline"))
        let g = gate(missing: { [.ytdlp] }, asks: { true }, fetch: { _, _ in throw failure })
        let f = FakeLauncher()
        let e = Engine(runtime: rt, jobs: f, tools: g)
        e.download("https://a")
        wait { !e.state.isBusy }
        XCTAssertEqual(e.state, .failed("Couldn't get yt-dlp from GitHub. Check your connection and try again."))
        XCTAssertEqual(f.launches.count, 0)
    }

    // MARK: the fetch

    func testVerifiedYtDlpIsInstalledAndRun() throws {
        let h = ytdlpRelease(sha: ToolFetcher.sha256(binary))
        let r = FakeRunner()
        r.answers["yt-dlp_macos --version"] = [(0, "2026.12.12\n")]
        var stages: [String] = []
        try ToolFetcher(runtime: rt, http: h, runner: r).install([.ytdlp]) { stages.append($0) }
        XCTAssertEqual(h.requested, ["https://github.com/yt-dlp/yt-dlp/releases/latest",
                                     "https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.12/SHA2-256SUMS",
                                     "https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.12/yt-dlp_macos"])
        XCTAssertEqual(try Data(contentsOf: rt.ytdlp), binary)
        XCTAssertTrue(rt.isInstalled(.ytdlp))
        XCTAssertEqual(r.calls, ["yt-dlp_macos --version"])
        XCTAssertEqual(stages, ["getting yt-dlp", "getting yt-dlp · 50%", "getting yt-dlp · 100%"])
        let left = try FileManager.default.contentsOfDirectory(atPath: rt.supportBin.path)
        XCTAssertEqual(left, ["yt-dlp"])
        XCTAssertTrue(logged.contains { $0.contains("download tools: yt-dlp 2026.12.12 installed") && $0.contains("matches") })
    }

    func testChecksumMismatchRefusesAndLogs() {
        let h = ytdlpRelease(sha: String(repeating: "0", count: 64))
        let r = FakeRunner()
        XCTAssertThrowsError(try ToolFetcher(runtime: rt, http: h, runner: r).install([.ytdlp]) { _ in }) { e in
            guard let f = e as? ToolFetchFailure, case .checksumMismatch(let asset, _, let got) = f.error else {
                return XCTFail("\(e)")
            }
            XCTAssertEqual(asset, "yt-dlp_macos")
            XCTAssertEqual(got, ToolFetcher.sha256(binary))
            XCTAssertEqual(f.userMessage, "The yt-dlp download didn't match its published checksum, so Beat Key threw it away. Try again later.")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: rt.ytdlp.path))
        XCTAssertEqual(r.calls, [])
        XCTAssertEqual(logged.filter { $0.contains("download tools: yt-dlp FAILED: checksum mismatch for yt-dlp_macos") }.count, 1)
    }

    func testDenoComesFromItsPinnedOfficialRelease() {
        let h = FakeHTTP()
        h.files["https://github.com/denoland/deno/releases/download/v2.9.8/deno-aarch64-apple-darwin.zip"] = Data("not deno".utf8)
        XCTAssertThrowsError(try ToolFetcher(runtime: rt, http: h, runner: FakeRunner()).install([.deno]) { _ in }) { e in
            guard let f = e as? ToolFetchFailure, case .checksumMismatch(_, let want, _) = f.error else { return XCTFail("\(e)") }
            XCTAssertEqual(want, "9f0bf660393da2eaff044cdc7444cb08c73f235849b61d224d825a194ce7c98e")
        }
        XCTAssertEqual(ToolRelease.deno(arch: "x86_64").absoluteString,
                       "https://github.com/denoland/deno/releases/download/v2.9.8/deno-x86_64-apple-darwin.zip")
        XCTAssertFalse(rt.isInstalled(.deno))
    }

    func testLaunchFailureRefusesTheCopy() {
        let h = ytdlpRelease(sha: ToolFetcher.sha256(binary))
        let r = FakeRunner()
        r.answers["yt-dlp_macos --version"] = [(-1, "Killed: 9")]
        XCTAssertThrowsError(try ToolFetcher(runtime: rt, http: h, runner: r).install([.ytdlp]) { _ in }) { e in
            XCTAssertEqual((e as? ToolFetchFailure)?.userMessage, "yt-dlp was downloaded but won't run on this Mac.")
        }
        XCTAssertFalse(rt.isInstalled(.ytdlp))
        XCTAssertTrue(logged.contains { $0.contains("download tools: yt-dlp FAILED: launch:") && $0.contains("Killed: 9") })
    }

    func testNetworkFailureIsLoggedAndExplained() {
        let h = FakeHTTP()
        h.failure = .network("The Internet connection appears to be offline.")
        XCTAssertThrowsError(try ToolFetcher(runtime: rt, http: h, runner: FakeRunner()).install([.ytdlp]) { _ in }) { e in
            XCTAssertEqual((e as? ToolFetchFailure)?.userMessage, "Couldn't get yt-dlp from GitHub. Check your connection and try again.")
        }
        XCTAssertTrue(logged.contains { $0.contains("download tools: yt-dlp FAILED: network:") })
    }

    func testLatestTagMustBeAYtDlpRelease() throws {
        XCTAssertEqual(try ToolRelease.ytdlpTag(fromLatest: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/tag/2026.12.12")!), "2026.12.12")
        XCTAssertEqual(try ToolRelease.ytdlpTag(fromLatest: URL(string: "https://github.com/yt-dlp/yt-dlp/releases/tag/2026.12.12.1")!), "2026.12.12.1")
        for bad in ["https://evil.example/yt-dlp/yt-dlp/releases/tag/2026.12.12",
                    "https://github.com/yt-dlp/yt-dlp/releases/tag/..%2F..",
                    "https://github.com/other/yt-dlp/releases/tag/2026.12.12"] {
            XCTAssertThrowsError(try ToolRelease.ytdlpTag(fromLatest: URL(string: bad)!), bad)
        }
        XCTAssertThrowsError(try ToolRelease.checksum(of: "yt-dlp_macos", in: "abc  yt-dlp_macos\n"))
    }
}
