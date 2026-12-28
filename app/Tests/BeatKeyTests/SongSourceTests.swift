import XCTest
@testable import BeatKey

final class SongSourceTests: XCTestCase {
    private let open: Set<String> = ["com.brave.Browser", "com.google.Chrome", "com.apple.Safari", "com.avid.ProTools"]

    private func asked(_ source: LiveSource, _ running: Set<String>) -> [String] {
        NowPlayingWatcher.browsersToAsk(source: source, running: running).map(\.id)
    }

    private func playing(_ name: String) -> [AnyHashable: Any] {
        ["Player State": "Playing", "Name": name, "Track ID": "id-\(name)"]
    }

    private func changes(source: LiveSource) -> [String] {
        let track = PlayerTrack(.spotify)
        let watcher = NowPlayingWatcher(source: source, tracks: [track])
        var heard: [String] = []
        watcher.start(onChange: { heard.append($0) })
        track.heard(playing("One"))
        track.heard(playing("Two"))
        watcher.stop()
        track.heard(playing("Three"))
        return heard
    }

    func testListeningToProToolsAsksNoBrowser() {
        XCTAssertEqual(asked(.app(bundleID: "com.avid.ProTools"), open), [])
    }

    func testListeningToOneBrowserAsksOnlyThatOne() {
        XCTAssertEqual(asked(.app(bundleID: "com.google.Chrome"), open), ["com.google.Chrome"])
        XCTAssertEqual(asked(.app(bundleID: "com.apple.Safari"), open), ["com.apple.Safari"])
    }

    func testABrowserThatIsNotOpenIsNeverAsked() {
        XCTAssertEqual(asked(.app(bundleID: "com.google.Chrome"), ["com.apple.Safari"]), [])
        XCTAssertEqual(asked(.system, ["com.avid.ProTools"]), [])
    }

    func testSystemAudioAndInputsAskEveryOpenBrowser() {
        XCTAssertEqual(Set(asked(.system, open)), open.subtracting(["com.avid.ProTools"]))
        XCTAssertEqual(Set(asked(.input(uid: "dev", channel: 0), open)), open.subtracting(["com.avid.ProTools"]))
    }

    func testSpotifyCannotSplitASongHeardFromAnotherApp() {
        XCTAssertEqual(changes(source: .app(bundleID: "com.avid.ProTools")), [])
    }

    func testSpotifyTrackChangeCountsWhenItIsHeard() {
        XCTAssertEqual(changes(source: .app(bundleID: "com.spotify.client")), ["One", "Two"])
        XCTAssertEqual(changes(source: .system), ["One", "Two"])
    }

    func testAskGivesNoNameFromAPlayerThatIsNotHeard() {
        let track = PlayerTrack(.spotify)
        track.heard(playing("One"))
        let watcher = NowPlayingWatcher(source: .app(bundleID: "com.avid.ProTools"), tracks: [track])
        let answered = expectation(description: "answered")
        watcher.ask { name in
            XCTAssertNil(name)
            answered.fulfill()
        }
        wait(for: [answered], timeout: 5)
    }
}
