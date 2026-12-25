import XCTest
@testable import BeatKey

final class PluginAnalyzeTests: XCTestCase {
    private final class FakeJobs: FileJobs {
        var events: [Event]
        var delay: TimeInterval = 0
        var files: [[URL]] = []
        init(_ events: [Event]) { self.events = events }
        func download(_ url: String, cookiesFile: URL?, onEvent: @escaping (Event) -> Void, onExit: @escaping (Int32) -> Void) { XCTFail("no download here") }
        func rename(_ item: RenameItem, onEvent: @escaping (Event) -> Void, onExit: @escaping (Int32) -> Void) { XCTFail("no rename here") }
        func analyze(_ files: [URL], onEvent: @escaping (Event) -> Void, onExit: @escaping (Int32) -> Void) {
            self.files.append(files)
            let events = self.events, delay = self.delay
            DispatchQueue.global().async {
                if delay > 0 { Thread.sleep(forTimeInterval: delay) }
                events.forEach(onEvent)
                onExit(0)
            }
        }
    }

    private var dir: URL!
    private var beat: URL!
    private var keep: [PluginDownloadListener] = []
    private var probes = 0

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("bk-plugin-analyze-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        beat = dir.appendingPathComponent("beat.wav")
        try Data([0]).write(to: beat)
        setenv("BEATKEY_LOG_DIR", dir.path, 1)
        probes = 0
    }

    override func tearDown() {
        unsetenv("BEATKEY_LOG_DIR")
        try? FileManager.default.removeItem(at: dir)
        super.tearDown()
    }

    private func logLines() -> [String] {
        ((try? String(contentsOf: PluginErrorLog.file, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    private func wait(_ secs: Double = 5, until: () -> Bool) {
        let end = Date().addingTimeInterval(secs)
        while Date() < end && !until() { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }

    private func request(_ kind: PluginDownload.Kind, path: String = "", bundle: String = "com.avid.ProTools", name: String = "Pro Tools") -> [AnyHashable: Any] {
        PluginDownload.Request(requestID: "r", kind: kind, path: path, hostBundleID: bundle, hostName: name, hostPid: 7).userInfo
    }

    private func make(_ jobs: FileJobs, _ w: PluginDownloadTests.Wire,
                      selection: @escaping (DAW, @escaping (SendOutcome, [URL]) -> Void) -> Void = { _, _ in XCTFail("no selection here") }) -> PluginDownloadListener {
        let l = PluginDownloadListener(transport: w.transport, jobs: { jobs }, tools: nil, savedLogin: { nil }, dropLogin: {},
                                       downloadsProbe: { self.probes += 1; return false },
                                       importer: { _, _ in XCTFail("no import here"); return .imported },
                                       reveal: { _ in XCTFail("nothing to show in Finder") }, selection: selection)
        keep.append(l)
        return l
    }

    private func reading(_ file: URL) -> Result {
        Result(file: file, name: file.lastPathComponent, bpm: "128.0", keys: [("Am", 81), ("C", 12), ("F", 4)], bpmExact: 128.01,
               tuningCents: -3, chroma: Array(repeating: 0.5, count: 12))
    }

    func testImportAudioAnswersWithTheWholeReading() {
        let w = PluginDownloadTests.Wire(), jobs = FakeJobs([.stage("analyzing"), .analyzed(reading(beat))])
        make(jobs, w).handle(request(.importAudio, path: beat.path))
        wait { !w.finals.isEmpty }
        XCTAssertEqual(jobs.files, [[beat]])
        XCTAssertEqual(w.finals, [.init(requestID: "r", final: true, ok: true, message: "Read beat.wav.", path: beat.path, bpm: "128.01", key: "Am",
                                        reading: PluginReading(name: "beat.wav", keys: ["Am", "C", "F"], percents: [81, 12, 4], bpm: 128, bpmExact: 128.01,
                                                               tuningCents: -3, chroma: Array(repeating: 0.5, count: 12)))])
        XCTAssertEqual(probes, 0, "reading a file asks nothing about the Downloads folder")
        XCTAssertEqual(logLines(), [])
    }

    func testImportingASoundWithNothingTonalAnswersWithTheTempoAndNoKey() {
        let drums = Result(file: beat, name: "beat.wav", bpm: "128.0", keys: [], bpmExact: 128.01)
        let w = PluginDownloadTests.Wire()
        make(FakeJobs([.analyzed(drums)]), w).handle(request(.importAudio, path: beat.path))
        wait { !w.finals.isEmpty }
        let reading = PluginReading(name: "beat.wav", keys: [], percents: [], bpm: 128, bpmExact: 128.01, tuningCents: nil, chroma: nil)
        XCTAssertEqual(w.finals, [.init(requestID: "r", final: true, ok: true, message: "Read beat.wav.", path: beat.path, bpm: "128.01", key: "",
                                        reading: reading)])
        XCTAssertEqual(PluginReading(reading.userInfo), reading)
    }

    func testImportFailuresEachSayWhyAndWriteOneLogLine() throws {
        let note = dir.appendingPathComponent("notes.txt")
        try Data([0]).write(to: note)
        let unread = Result(file: beat, name: "beat.wav", bpm: nil, keys: [])
        let refused = Result(file: beat, name: "beat.wav", bpm: nil, keys: [], readError: "permission")
        let cases: [(String, [Event], String)] = [
            (note.path, [], "Beat Key can't read that kind of file."),
            (dir.appendingPathComponent("gone.wav").path, [], "That file is gone."),
            (beat.path, [.analyzed(unread)], "No BPM or key found in beat.wav. It may be too short."),
            (beat.path, [.analyzed(refused)], "macOS won't let Beat Key read beat.wav. Allow it in System Settings, Privacy & Security, Files and Folders."),
            (beat.path, [.error("The analyzer is incomplete. Run Doctor.")], "The analyzer is incomplete. Run Doctor."),
            (beat.path, [], "Beat Key stopped before it read the file."),
        ]
        for (path, events, message) in cases {
            let before = logLines().count, w = PluginDownloadTests.Wire()
            make(FakeJobs(events), w).handle(request(.importAudio, path: path, name: "Logic Pro"))
            wait { !w.finals.isEmpty }
            XCTAssertEqual(w.finals.map(\.message), [message])
            XCTAssertEqual(w.finals.first?.ok, false)
            XCTAssertNil(w.finals.first?.reading)
            let lines = logLines().dropFirst(before)
            XCTAssertEqual(lines.count, 1, message)
            XCTAssertTrue(lines.first?.contains("[plugin host=Logic Pro] import-audio: ") ?? false, "\(lines)")
        }
    }

    func testAnalyzeSelectionReadsWhatTheHostsDriverGives() {
        let w = PluginDownloadTests.Wire(), jobs = FakeJobs([.analyzed(reading(beat))])
        var asked: [DAW] = []
        let second = dir.appendingPathComponent("other.wav")
        make(jobs, w, selection: { d, done in asked.append(d); done(SendOutcome(daw: d, ok: true, message: ""), [self.beat, second]) })
            .handle(request(.analyzeSelection))
        wait { !w.finals.isEmpty }
        XCTAssertEqual(asked, [.proTools])
        XCTAssertEqual(jobs.files, [[beat]])
        XCTAssertEqual(w.finals.first?.message, "Read beat.wav, the first of 2 clips.")
        XCTAssertEqual(w.finals.first?.reading?.keys.first, "Am")
    }

    func testAnalyzeSelectionFailuresEachSayWhyAndWriteOneLogLine() {
        let cases: [(String, String, SendOutcome, String)] = [
            ("com.avid.ProTools", "Pro Tools", SendOutcome(daw: .proTools, ok: false, message: "Select a clip in the Pro Tools Edit window first (no clips)."),
             "Select a clip in the Pro Tools Edit window first (no clips)."),
            ("com.avid.ProTools", "Pro Tools", SendOutcome(daw: .proTools, ok: true, message: ""), "Nothing came back from Pro Tools."),
            ("com.apple.logic10", "Logic Pro", SendOutcome(daw: .logic, ok: true, message: ""), "Logic Pro can't give Beat Key its selection."),
            ("com.who.knows", "Who", SendOutcome(daw: .logic, ok: true, message: ""), "Who can't give Beat Key its selection."),
        ]
        for (bundle, name, outcome, message) in cases {
            let before = logLines().count, w = PluginDownloadTests.Wire()
            make(FakeJobs([]), w, selection: { _, done in done(outcome, []) }).handle(request(.analyzeSelection, bundle: bundle, name: name))
            wait { !w.finals.isEmpty }
            XCTAssertEqual(w.finals.map(\.message), [message])
            XCTAssertEqual(logLines().count, before + 1, message)
            XCTAssertTrue(logLines().last?.contains("[plugin host=\(name)] analyze-selection: ") ?? false, "\(logLines())")
        }
    }

    func testProToolsExportFolderIsRemovedAfterTheRead() throws {
        let temp = ProToolsDriver.exportFolder()
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        let clip = temp.appendingPathComponent("clip.wav")
        try Data([0]).write(to: clip)
        let w = PluginDownloadTests.Wire()
        make(FakeJobs([.analyzed(reading(clip))]), w, selection: { d, done in done(SendOutcome(daw: d, ok: true, message: ""), [clip]) })
            .handle(request(.analyzeSelection))
        wait { !w.finals.isEmpty }
        XCTAssertEqual(w.finals.first?.ok, true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.path))
        ProToolsDriver.discard([beat])
        XCTAssertTrue(FileManager.default.fileExists(atPath: beat.path), "only Beat Key's own export folder is removed")
    }

    func testOneRunAtATime() {
        let w = PluginDownloadTests.Wire(), jobs = FakeJobs([.analyzed(reading(beat))])
        jobs.delay = 0.2
        let l = make(jobs, w)
        l.handle(request(.importAudio, path: beat.path))
        l.handle(request(.importAudio, path: beat.path))
        XCTAssertEqual(w.finals.map(\.message), ["Beat Key is already reading a file. Try again when it's done."])
        wait { w.finals.count == 2 }
        XCTAssertEqual(w.finals.last?.ok, true)
    }

    func testTheContract() {
        let req = PluginDownload.Request(requestID: "x", kind: .importAudio, path: "/a/b.wav", hostBundleID: "b", hostName: "h", hostPid: 3)
        XCTAssertEqual(PluginDownload.Request.decode(req.userInfo).request, req)
        XCTAssertEqual(req.userInfo["proto"] as? Int, 2, "an app older than the plug-in refuses it out loud")
        let link = PluginDownload.Request(requestID: "x", url: "https://youtu.be/a", placement: nil, hostBundleID: "b", hostName: "h", hostPid: 3)
        XCTAssertEqual(link.userInfo["proto"] as? Int, 1, "an older app still takes a DOWNLOAD")
        XCTAssertNotNil(PluginDownload.Request.decode(["requestID": "x", "proto": 2, "kind": "import", "path": "b.wav"]).refusal)
        XCTAssertNotNil(PluginDownload.Request.decode(["requestID": "x", "proto": 2, "kind": "dance"]).refusal)
        XCTAssertNotNil(PluginDownload.Request.decode(["requestID": "x", "proto": 1, "kind": "import", "path": "/b.wav"]).refusal)
        let good = PluginReading(name: "a", keys: ["C"], percents: [50], bpm: 90, bpmExact: nil, tuningCents: nil, chroma: nil)
        XCTAssertEqual(PluginReading(good.userInfo), good)
        for (k, v) in [("bpm", Double.nan), ("bpm", 0), ("keys", 3), ("percents", [1.0, 2.0]), ("name", 4)] as [(String, Any)] {
            var bad = good.userInfo
            bad[k] = v
            XCTAssertNil(PluginReading(bad), k)
        }
    }

    func testTheButtonShowsWhereTheAppCanReadASelection() {
        for d in DAW.allCases {
            for b in d.bundlePrefixes { XCTAssertEqual(SelectionHost.of(bundleID: b, name: "") != nil, d.canAnalyzeSelection, b) }
            for n in d.namePrefixes { XCTAssertEqual(SelectionHost.of(bundleID: "", name: n) != nil, d.canAnalyzeSelection, n) }
        }
        XCTAssertEqual(DAW.allCases.filter(\.canAnalyzeSelection), [.proTools, .ableton, .reaper])
    }

    func testThePanelTakesTheAppsFileTypes() {
        let one = AudioPanel.make(multiple: false), app = Intake.makePanel()
        XCTAssertFalse(one.allowsMultipleSelection)
        XCTAssertTrue(app.allowsMultipleSelection)
        XCTAssertEqual(one.allowedContentTypes, app.allowedContentTypes)
    }

    func testServeARealFileToThePlugin() throws {
        let env = ProcessInfo.processInfo.environment
        guard let bin = env["BKP_IMPORT_BIN"], let suffix = env["BKP_IMPORT_WIRE"] else {
            throw XCTSkip("set BKP_IMPORT_BIN and BKP_IMPORT_WIRE, then run plugin/test/import-proof.sh")
        }
        let real = PluginSendListener.Transport.distributed
        func name(_ n: Notification.Name) -> Notification.Name { .init(n.rawValue + "." + suffix) }
        var served = 0
        let wire = PluginSendListener.Transport(post: { n, i in
            real.post(name(n), i)
            if (i["final"] as? Bool) == true { served += 1 }
        }, observe: { n, h in real.observe(name(n), h) })
        let jobs = CoreFileJobs(reader: { FileReader(binDir: URL(fileURLWithPath: bin), weights: CoreTestSupport.weights) })
        let l = PluginDownloadListener(transport: wire, jobs: { jobs })
        l.install()
        let want = Int(env["BKP_IMPORT_COUNT"] ?? "1") ?? 1
        wait(180) { served >= want }
        XCTAssertEqual(served, want)
    }
}
