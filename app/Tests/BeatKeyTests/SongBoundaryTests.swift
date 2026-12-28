import XCTest
@testable import BeatKey

final class SongBoundaryTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000_000)

    func reading(_ key: String = "Ebm", _ pct: Int = 85, bpm: String? = "128.0", locked: Bool = true) -> Result {
        Result(file: LiveSession.songFile(1), name: "LIVE", bpm: bpm,
               keys: [(key, pct), ("Gb", 8), ("Bbm", 4)], bpmExact: bpm == nil ? nil : 128.02, keyLocked: locked)
    }
    func store() -> RecentStore {
        let name = TestPrefs.name("beatkey-tests-")
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return RecentStore(defaults: d)
    }

    final class FakeSignal: SongSignal { var count = 0; func newSong() { count += 1 } }
    final class FakeWatcher: NowPlayingWatching {
        var change: ((String) -> Void)?
        var asks: [(String?) -> Void] = []
        var stopped = false
        func start(onChange: @escaping (String) -> Void) { change = onChange }
        func ask(_ answer: @escaping (String?) -> Void) { asks.append(answer) }
        func stop() { stopped = true }
    }

    // MARK: the analyzer's line

    func testParsesBoundaryLines() {
        XCTAssertEqual(LiveEvent.parse(line: #"{"event":"boundary","reason":"audio","scores":{"disappeared":0.8,"grid":"phase"}}"#, song: LiveSession.songFile(1)),
                       .boundary(LiveBoundary(reason: .audio)))
        XCTAssertEqual(LiveEvent.parse(line: #"{"event":"boundary","reason":"title"}"#, song: LiveSession.songFile(1)),
                       .boundary(LiveBoundary(reason: .title)))
        XCTAssertEqual(LiveEvent.parse(line: #"{"event":"boundary"}"#, song: LiveSession.songFile(1)), .boundary(LiveBoundary(reason: .audio)))
    }

    func testBoundaryStartsTheReadingOver() {
        var s = LiveSession()
        s.begin(why: "test")
        s.feed(.reading(reading()))
        s.feed(.boundary(LiveBoundary(reason: .audio)))
        XCTAssertEqual(s.state, .listening)
    }

    // MARK: one entry per song

    func testEachSongIsItsOwnRecentReading() {
        var clock = t0
        let tracker = SongTracker(makeWatcher: { nil }, now: { clock })
        let recents = store()
        tracker.recents = recents
        tracker.begin(signal: nil)
        tracker.observe(.reading(reading("Ebm", 85)))            // green
        clock += 30
        tracker.observe(.boundary(LiveBoundary(reason: .audio)))
        XCTAssertEqual(tracker.lastBoundary, LiveBoundary(reason: .audio))
        tracker.observe(.reading(reading("Am", 90, bpm: "140.0")))
        clock += 40
        tracker.end()
        XCTAssertEqual(recents.readings.count, 2)
        XCTAssertEqual(recents.readings[0].keys.first?.name, "Am")
        XCTAssertEqual(recents.readings[1].keys.first?.name, "Ebm")
        XCTAssertTrue(recents.readings[1].name.hasPrefix("Live "))
        XCTAssertNotEqual(recents.readings[0].path, recents.readings[1].path)
    }

    func testShortUnsureSongIsNotKept() {
        var clock = t0
        let tracker = SongTracker(makeWatcher: { nil }, now: { clock })
        let recents = store()
        tracker.recents = recents
        tracker.begin(signal: nil)
        clock += 4
        tracker.observe(.reading(reading("Ebm", 50, locked: false)))            // amber, 4 s in
        clock += 6
        tracker.observe(.boundary(LiveBoundary(reason: .audio)))
        XCTAssertTrue(recents.readings.isEmpty)
        clock += 16
        tracker.observe(.reading(reading("Ebm", 50, locked: false)))            // amber but 16 s long: kept
        tracker.end()
        XCTAssertEqual(recents.readings.count, 1)
    }

    func testLastGreenReadingWins() {
        var log = SongLog(started: t0)
        log.feed(reading("Ebm", 50, locked: false), secs: 6)
        log.feed(reading("Ebm", 88), secs: 10)
        log.feed(reading("Gb", 40, locked: false), secs: 20)                   // unsure later: the green one stands
        XCTAssertEqual(log.entry()?.keys.first?.0, "Ebm")
        XCTAssertEqual(log.entry()?.keys.first?.1, 88)
    }

    func listen(_ recents: RecentStore, now: @escaping () -> Date) -> LiveController {
        let name = TestPrefs.name("beatkey-tests-")
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        let tracker = SongTracker(makeWatcher: { nil }, now: now)
        tracker.recents = recents
        return LiveController(settings: LiveSettings(defaults: d, systemAvailable: false),
                              launch: { _, _, _ in LiveTests.FakePipe() }, makeCapture: { _ in LiveTests.FakeCapture() },
                              now: now, songs: tracker)
    }

    func testListenKeepsTheLastGreenReadingOverALaterUnsureOne() {
        var clock = t0
        let recents = store()
        let c = listen(recents, now: { clock })
        c.start()
        for _ in 0..<KeyLock.readings { clock += 2; c.handle(.reading(reading("Ebm", 88))) }
        XCTAssertEqual(c.state.lamp, .locked)
        for _ in 0..<2 { clock += 2; c.handle(.reading(reading("F#", 40))) }
        XCTAssertEqual(c.state.lamp, .unsure)
        c.stop()
        XCTAssertEqual(recents.readings.map { $0.keys.first?.name }, ["Ebm"])
    }

    func testListenDropsAShortSongThatNeverLocked() {
        var clock = t0
        let recents = store()
        let c = listen(recents, now: { clock })
        c.start()
        clock += 4
        c.handle(.reading(reading("Ebm", 50)))
        clock += 2
        c.handle(.boundary(LiveBoundary(reason: .audio)))
        XCTAssertTrue(recents.readings.isEmpty)
        clock += 16
        c.handle(.reading(reading("Am", 50)))
        c.stop()
        XCTAssertEqual(recents.readings.map { $0.keys.first?.name }, ["Am"])
    }

    func testReadingsStillInFlightAfterNewSongReachNeitherTheScreenNorTheLog() {
        var clock = t0
        let recents = store()
        let c = listen(recents, now: { clock })
        c.start()
        c.handle(.ready)
        c.reset()
        for _ in 0..<KeyLock.readings { clock += 4; c.handle(.reading(reading("Ebm", 88))) }
        XCTAssertEqual(c.state, .listening)
        c.stop()
        XCTAssertTrue(recents.readings.isEmpty)
    }

    func testANothingTonalTailDoesNotReplaceTheSureKey() {
        var log = SongLog(started: t0)
        log.feed(reading("Ebm", 88), secs: 10)
        var drums = reading()
        drums.keys = []
        log.feed(drums, secs: 20)
        XCTAssertEqual(log.entry()?.keys.first?.0, "Ebm")
    }

    func testANothingTonalIntroDoesNotKeepAShortUnsureSong() {
        var log = SongLog(started: t0)
        var drums = reading(locked: false)
        drums.keys = []
        log.feed(drums, secs: 2)
        log.feed(reading("Ebm", 50, locked: false), secs: 6)
        XCTAssertNil(log.entry())
    }

    // MARK: player titles

    func testTitleChangeClosesTheSongAndFlushesTheAnalyzer() {
        var clock = t0
        let w = FakeWatcher()
        let sig = FakeSignal()
        let tracker = SongTracker(makeWatcher: { w }, now: { clock })
        let recents = store()
        tracker.recents = recents
        tracker.begin(signal: sig)
        tracker.observe(.ready)
        XCTAssertEqual(w.asks.count, 1, "asked once when Listen starts")
        w.asks[0]("Artist - First Beat")
        XCTAssertEqual(tracker.title, "Artist - First Beat")
        tracker.observe(.reading(reading("Ebm", 85)))
        clock += 60
        w.change?("Artist - Second Beat")
        XCTAssertEqual(sig.count, 1)
        XCTAssertEqual(recents.readings.first?.name, "Artist - First Beat")
        // old-buffer readings until the analyzer's own flush comes back are ignored
        tracker.observe(.reading(reading("Ebm", 85)))
        XCTAssertNil(tracker.song?.best)
        tracker.observe(.boundary(LiveBoundary(reason: .title)))
        XCTAssertEqual(tracker.lastBoundary, LiveBoundary(reason: .title, title: "Artist - Second Beat"))
        XCTAssertEqual(recents.readings.count, 1)                // the flush echo closes nothing
        tracker.observe(.reading(reading("Am", 90)))
        clock += 30
        tracker.end()
        XCTAssertTrue(w.stopped)
        XCTAssertEqual(recents.readings.first?.name, "Artist - Second Beat")
        XCTAssertEqual(recents.readings.first?.keys.first?.name, "Am")
        XCTAssertEqual(w.asks.count, 1, "a player's own change is never followed by an ask")
    }

    func testNamesAreAskedOnlyAtTheStartAndAtANewSongTheAnalyzerFound() {
        var clock = t0
        let w = FakeWatcher()
        let tracker = SongTracker(makeWatcher: { w }, now: { clock })
        tracker.begin(signal: FakeSignal())
        tracker.observe(.ready)
        XCTAssertEqual(w.asks.count, 1)
        for _ in 0..<30 { tracker.observe(.reading(reading())); clock += 2 }
        XCTAssertEqual(w.asks.count, 1, "readings never ask")
        tracker.observe(.boundary(LiveBoundary(reason: .audio)))
        XCTAssertEqual(w.asks.count, 2)
        clock += 1
        w.asks[1]("Tab Beat")
        XCTAssertEqual(tracker.song?.title, "Tab Beat")
        XCTAssertEqual(tracker.lastBoundary, LiveBoundary(reason: .audio, title: "Tab Beat"))
        tracker.observe(.reset)
        XCTAssertEqual(w.asks.count, 3)
        w.asks[1]("Late Answer")
        XCTAssertNil(tracker.song?.title, "an answer for an older song never names this one")
        w.asks[2](nil)
        XCTAssertNil(tracker.song?.title)
    }

    func testNewSongAsksForTheNameAgain() {
        var clock = t0
        let w = FakeWatcher()
        let tracker = SongTracker(makeWatcher: { w }, now: { clock })
        let recents = store()
        tracker.recents = recents
        let signal = FakeSignal()
        defer { withExtendedLifetime(signal) {} }
        tracker.begin(signal: signal)
        tracker.observe(.ready)
        w.asks[0]("X - One")
        clock += 5
        XCTAssertTrue(tracker.newSong())
        XCTAssertNil(tracker.title)
        guard w.asks.count == 2 else { return XCTFail("New Song asked for no name: \(w.asks.count) ask(s)") }
        w.asks[1]("X - One")
        XCTAssertTrue(tracker.observe(.boundary(LiveBoundary(reason: .title))), "the analyzer's answer to New Song")
        XCTAssertEqual(tracker.title, "X - One")
        clock += 30
        tracker.observe(.reading(reading("Am", 90)))
        tracker.end()
        XCTAssertEqual(recents.readings.map(\.name), ["X - One"])
    }

    func testSpotifyNotificationGivesTheTrackOnlyWhilePlaying() {
        let f = PlayerFormat.spotify
        XCTAssertEqual(f.note.rawValue, "com.spotify.client.PlaybackStateChanged")
        XCTAssertNil(PlayerTrack.entry(f, ["Player State": "Stopped"]))
        XCTAssertNil(PlayerTrack.entry(f, ["Player State": "Paused", "Track ID": "spotify:track:1", "Name": "One", "Artist": "X"]))
        XCTAssertEqual(PlayerTrack.entry(f, ["Player State": "Playing", "Track ID": "spotify:track:1", "Name": "One", "Artist": "X"]),
                       NowPlayingEntry(key: "spotify", identity: "spotify:track:1", title: "X - One"))
        let s = PlayerTrack(f)
        var changes: [String] = []
        s.onChange = { changes.append($0) }
        s.heard(["Player State": "Playing", "Track ID": "spotify:track:1", "Name": "One", "Artist": "X"])
        s.heard(["Player State": "Paused", "Track ID": "spotify:track:1", "Name": "One", "Artist": "X"])
        XCTAssertNil(s.playing)
        s.heard(["Player State": "Playing", "Track ID": "spotify:track:1", "Name": "One", "Artist": "X"])
        s.heard(["Player State": "Playing", "Track ID": "spotify:track:2", "Name": "Two", "Artist": "X"])
        XCTAssertEqual(changes, ["X - One", "X - Two"])
        XCTAssertEqual(s.playing?.title, "X - Two")
    }

    func testAppleMusicNotificationGivesTheTrackOnlyWhilePlaying() {
        let f = PlayerFormat.music
        XCTAssertEqual(f.note.rawValue, "com.apple.Music.playerInfo")
        XCTAssertNil(PlayerTrack.entry(f, ["Player State": "Stopped"]))
        XCTAssertNil(PlayerTrack.entry(f, ["Player State": "Paused", "Name": "One", "Artist": "X", "PersistentID": 11]))
        XCTAssertEqual(PlayerTrack.entry(f, ["Player State": "Playing", "Name": "One", "Artist": "X", "PersistentID": 11]),
                       NowPlayingEntry(key: "music", identity: "11", title: "X - One"))
        XCTAssertEqual(PlayerTrack.entry(f, ["Player State": "Playing", "Name": "Radio"]),
                       NowPlayingEntry(key: "music", identity: "Radio", title: "Radio"))
        var lines: [String] = []
        AppLog.sink = { lines.append($0) }
        defer { AppLog.sink = nil }
        let m = PlayerTrack(f)
        var changes: [String] = []
        m.onChange = { changes.append($0) }
        m.heard(["Player State": "Playing", "Name": "One", "Artist": "X", "PersistentID": 11])
        m.heard(["Player State": "Paused", "Name": "One", "Artist": "X", "PersistentID": 11])
        XCTAssertNil(m.playing)
        m.heard(["Player State": "Playing", "Name": "One", "Artist": "X", "PersistentID": 11])
        m.heard(["Player State": "Playing", "Name": "Two", "Artist": "X", "PersistentID": 12])
        m.heard(["Player State": "Stopped"])
        XCTAssertEqual(changes, ["X - One", "X - Two"])
        XCTAssertTrue(lines.contains { $0.contains("songname: apple music playing Two") }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.contains("songname: apple music paused One") }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.contains("songname: apple music stopped -") }, "\(lines)")
        XCTAssertFalse(lines.contains { $0.contains("ERROR") }, "\(lines)")
    }

    func testAPlayingNotificationMissingKeysLogsAnErrorAndGivesNoTrack() {
        var lines: [String] = []
        AppLog.sink = { lines.append($0) }
        defer { AppLog.sink = nil }
        let m = PlayerTrack(.music), s = PlayerTrack(.spotify)
        var changes: [String] = []
        m.onChange = { changes.append($0) }
        s.onChange = { changes.append($0) }
        m.heard(["Player State": "Playing", "Artist": "X"])
        s.heard(["Player State": "Playing", "Name": "One", "Artist": "X"])
        XCTAssertNil(m.playing)
        XCTAssertNil(s.playing)
        XCTAssertTrue(changes.isEmpty)
        XCTAssertTrue(lines.contains { $0.contains("ERROR songname: apple music notification is missing Name") }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.contains("ERROR songname: spotify notification is missing Track ID") }, "\(lines)")
    }

    func testAPlayerBeatsTabsAndEitherPlayerCountsAsOne() {
        let tab = NowPlayingEntry(key: "brave:1.1", identity: "T", title: "Tab")
        let music = NowPlayingEntry(key: "music", identity: "1", title: "M")
        XCTAssertEqual(TitleTracker.current([tab, music]), "M")
    }

    /// The core reports song changes by snapshot, so a flush's title echo can be folded into a gap reset
    /// or an audio boundary and never arrive. Any song change ends the wait: readings count again.
    func testAnyNewSongEndsTheWaitForTheFlush() {
        for change in [LiveEvent.reset, .boundary(LiveBoundary(reason: .audio))] {
            let w = FakeWatcher(), sig = FakeSignal()
            let tracker = SongTracker(makeWatcher: { w }, now: { self.t0 })
            tracker.begin(signal: sig)
            tracker.observe(.ready)
            w.change?("Artist - Second Beat")
            XCTAssertTrue(tracker.awaitingFlush)
            tracker.observe(change)
            XCTAssertFalse(tracker.awaitingFlush, "\(change)")
            XCTAssertFalse(tracker.observe(.reading(reading("Am", 90))))
            XCTAssertNotNil(tracker.song?.best, "\(change)")
            XCTAssertTrue(tracker.newSong())                      // New Song's wait ends the same way
            tracker.observe(change)
            XCTAssertFalse(tracker.observe(.reading(reading("Am", 90))), "\(change)")
        }
    }

    func testTitleRightAfterAnAudioBoundaryNamesThatSong() {
        var clock = t0
        let w = FakeWatcher()
        let sig = FakeSignal()
        let tracker = SongTracker(makeWatcher: { w }, now: { clock })
        tracker.begin(signal: sig)
        tracker.observe(.ready)
        clock += 60
        tracker.observe(.boundary(LiveBoundary(reason: .audio)))
        clock += 3
        w.change?("Next Beat")
        XCTAssertEqual(sig.count, 0)                             // no second flush
        XCTAssertEqual(tracker.song?.title, "Next Beat")
        XCTAssertEqual(tracker.lastBoundary, LiveBoundary(reason: .audio, title: "Next Beat"))
    }

    private func track(_ name: String, _ state: String = "Playing") -> [AnyHashable: Any] {
        ["Player State": state, "Name": name, "Artist": "X", "Track ID": "id-\(name)"]
    }

    func testTheFirstTrackAPlayerAnnouncesIsASongChange() {
        let p = PlayerTrack(.spotify)
        var changes: [String] = []
        p.onChange = { changes.append($0) }
        p.heard(track("Two"))
        XCTAssertEqual(changes, ["X - Two"])
        p.heard(track("Two"))
        XCTAssertEqual(changes, ["X - Two"], "the same track again is not a new song")
    }

    func testPausingAndResumingTheFirstTrackIsNotASongChange() {
        let p = PlayerTrack(.spotify)
        var changes: [String] = []
        p.onChange = { changes.append($0) }
        p.heard(track("One", "Paused"))
        p.heard(track("One"))
        XCTAssertEqual(changes, [])
        p.heard(track("Two", "Paused"))
        p.heard(track("Two"))
        XCTAssertEqual(changes, ["X - Two"], "a track picked while paused counts when it plays")
    }

    func testATrackHeardWhileListenIsOffIsKnownWhenListenStarts() {
        let p = PlayerTrack(.spotify)
        p.heard(track("One"))
        var changes: [String] = []
        p.onChange = { changes.append($0) }
        p.heard(track("One"))
        XCTAssertEqual(changes, [])
        p.heard(track("Two"))
        XCTAssertEqual(changes, ["X - Two"])
    }

    func testTheFirstSongChangeSpotifyAnnouncesStartsANewSongInListen() {
        var clock = t0
        let spotify = PlayerTrack(.spotify)
        let sig = FakeSignal()
        let recents = store()
        let tracker = SongTracker(makeWatcher: { NowPlayingWatcher(source: .app(bundleID: "com.spotify.client"), tracks: [spotify]) },
                                  now: { clock })
        tracker.recents = recents
        tracker.begin(signal: sig)
        tracker.observe(.ready)
        tracker.observe(.reading(reading("Ebm", 85)))
        clock += 60
        spotify.heard(track("Two"))
        XCTAssertEqual(sig.count, 1, "the analyzer starts over")
        XCTAssertEqual(tracker.title, "X - Two")
        XCTAssertEqual(recents.readings.map { $0.keys.first?.name }, ["Ebm"], "the first song is saved on its own")
        tracker.end()
    }

    func testCurrentTitleAndTabTitleCleanup() {
        XCTAssertEqual(TitleTracker.cleanTabTitle("(3) Dark Beat | 140 BPM - YouTube"), "Dark Beat | 140 BPM")
        XCTAssertEqual(TitleTracker.cleanTabTitle("Song - YouTube Music"), "Song")
        let tabs = TitleTracker.parse("12\t-\t(1) Beat One - YouTube\n13\t-\tYouTube\n", prefix: "brave")
        XCTAssertEqual(tabs, [NowPlayingEntry(key: "brave:12", identity: "Beat One", title: "Beat One")])
        let sp = [NowPlayingEntry(key: "spotify", identity: "spotify:track:9", title: "Artist - Song")]
        XCTAssertEqual(TitleTracker.current(tabs + sp), "Artist - Song")
        XCTAssertEqual(TitleTracker.current(tabs), "Beat One")
        XCTAssertNil(TitleTracker.current(tabs + [NowPlayingEntry(key: "brave:14", identity: "B", title: "B")]))
    }

    /// A player that refuses Automation (or whose script fails) is logged once per Listen, not every poll and
    /// never silently: title splitting stops for that player and the log says why.
    func testScriptFailureIsLoggedOncePerPlayer() {
        var lines: [String] = []
        AppLog.sink = { lines.append($0) }
        defer { AppLog.sink = nil }
        var said = Set<String>()
        let refused: NSDictionary = [NSAppleScript.errorNumber: -1743, NSAppleScript.errorMessage: "Not authorized to send Apple events to Spotify."]
        NowPlayingWatcher.noteFailure("com.spotify.client", refused, said: &said)
        NowPlayingWatcher.noteFailure("com.spotify.client", refused, said: &said)
        NowPlayingWatcher.noteFailure("com.brave.Browser", [NSAppleScript.errorNumber: -1728], said: &said)
        XCTAssertEqual(lines.count, 2, lines.joined(separator: "\n"))
        XCTAssertTrue(lines[0].contains("com.spotify.client") && lines[0].contains("-1743") && lines[0].contains("Automation"), lines[0])
        XCTAssertTrue(lines[1].contains("com.brave.Browser") && lines[1].contains("-1728"), lines[1])
    }

    func testWatcherOnlyRunsInTheApp() {
        XCTAssertFalse(NowPlayingWatcher.inApp)                  // swift test: never asks the players
    }
}
