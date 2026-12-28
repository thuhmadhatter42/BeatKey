import AppKit
import CBeatKey
import SwiftUI
import XCTest
@testable import BeatKey

enum RuleOutFixture {
    static let beat = URL(fileURLWithPath: "/x/Beats/Beat A.wav")

    static func ranking(_ shares: [Int: Double]) -> KeyRanking {
        let rest = (0..<24).filter { shares[$0] == nil }
        let spare = max(0, 100 - shares.values.reduce(0, +))
        var entries = shares.sorted { $0.value > $1.value }.map { KeyRanking.Entry(key: $0.key, share: $0.value) }
        entries += rest.map { KeyRanking.Entry(key: $0, share: spare / Double(rest.count)) }
        return KeyRanking(entries: entries)!
    }

    static let ebm = 7, fSharp = 12, bbm = 21, bb = 20, eb = 6

    static let beatRanking = ranking([ebm: 86, fSharp: 9, bbm: 3.5, bb: 0.9, eb: 0.3])

    static func result(file: URL = beat, name: String = "Beat A.wav", ranking: KeyRanking? = beatRanking) -> Result {
        Result(file: file, name: name, bpm: "128.0", keys: ranking.map { $0.choices(0) } ?? [("Ebm", 86), ("F#", 9), ("Bbm", 4)],
               bpmExact: 128.04, tuningCents: 12, ranking: ranking)
    }

    static func settings() -> SpellingSettings { SpellingSettings() }
}

final class RuleOutTests: XCTestCase {
    typealias F = RuleOutFixture

    func names(_ keys: [(String, Int)]) -> [String] { keys.map { $0.0 } }

    func testNothingRuledOutIsTheDetectorsOwnList() {
        XCTAssertEqual(names(F.beatRanking.choices(0)), ["Ebm", "F#", "Bbm"])
        XCTAssertEqual(F.beatRanking.choices(0).map { $0.1 }, [86, 9, 4])
        let r = F.result()
        XCTAssertEqual(r.respelled(choice: nil, ruling: nil), r.respelled(choice: nil))
    }

    func testRuledOutKeyLeavesAndTheListRefillsToThree() {
        let mask = KeyRanking.bit(F.fSharp)
        let shown = F.beatRanking.choices(mask)
        XCTAssertEqual(names(shown), ["Ebm", "Bbm", "Bb"])
        XCTAssertEqual(shown.count, 3)
    }

    func testPercentsAreEachKeysShareOfTheKeysStillAllowed() {
        let mask = KeyRanking.bit(F.ebm)
        let allowed = F.beatRanking.entries.filter { $0.key != F.ebm }
        let total = allowed.reduce(0) { $0 + $1.share }
        let shown = F.beatRanking.choices(mask)
        XCTAssertEqual(names(shown), ["F#", "Bbm", "Bb"])
        for (i, k) in shown.enumerated() {
            XCTAssertEqual(k.1, Int((100 * allowed[i].share / total).rounded(.toNearestOrEven)), k.0)
        }
        XCTAssertEqual(shown[0].1, 64)
        XCTAssertGreaterThan(shown[0].1, 9, "ruling the leader out raises the others' shares")
    }

    func testMajorAndMinorAreNeverWeighedDifferently() {
        let a = KeyRanking(entries: (0..<24).map { KeyRanking.Entry(key: $0, share: 100.0 / 24) })!
        XCTAssertEqual(Set(a.choices(0).map { $0.1 }), [4])
        XCTAssertEqual(Set(a.choices(KeyRanking.bit(0)).map { $0.1 }), [4])
    }

    func testRuleOutsStopAtThreeKeysLeft() {
        var mask: UInt32 = 0
        for k in 0..<24 { mask = KeyRanking.adding(k, to: mask) }
        XCTAssertEqual(mask.nonzeroBitCount, KeyRanking.mostRuledOut)
        XCTAssertEqual(F.beatRanking.choices(mask).count, 3)
        XCTAssertEqual(KeyRanking.adding(5, to: mask), mask)
        XCTAssertEqual(KeyRanking.adding(99, to: 0), 0)
    }

    func testARankingThatIsNotARankingIsRefused() {
        XCTAssertNil(KeyRanking(entries: []))
        XCTAssertNil(KeyRanking(entries: (0..<24).map { _ in KeyRanking.Entry(key: 3, share: 1) }))
        XCTAssertNil(KeyRanking(entries: (0..<24).map { KeyRanking.Entry(key: $0, share: .nan) }))
        XCTAssertNil(KeyRanking(json: [[0, 1.0]]))
        XCTAssertNil(KeyRanking(json: nil))
        XCTAssertEqual(KeyRanking(json: F.beatRanking.json), F.beatRanking)
    }

    func testRulingOutNumberOneMakesTheNextKeyTheKeyInUse() throws {
        let s = F.settings()
        let raw = F.result()
        XCTAssertTrue(s.ruleOut("Ebm", of: raw, from: .topKeys))
        let shown = raw.respelled(choice: s.manualKey, ruling: s.ruling)
        XCTAssertEqual(shown.keyInUse?.name, "F#")
        XCTAssertEqual(names(shown.keys), ["F#", "Bbm", "Bb"])
        XCTAssertEqual(shown.ruledOut, KeyRanking.bit(F.ebm))
        XCTAssertEqual(shown.ruledOutNames, ["Ebm"])

        XCTAssertEqual(SendPayload(shown).key, "F#")
        var state = PocketState()
        state.readout = .result(shown, page: nil, download: true, options: ResultOptions())
        XCTAssertTrue(state.canAutoTune)
        XCTAssertEqual(state.result?.keyInUse?.name, "F#")
        XCTAssertEqual(MenuBarReadout.of(raw, choice: nil, ruling: s.ruling).text?.hasPrefix("F# "), true)
        XCTAssertEqual(RenameItem.make(raw, choice: nil, ruling: s.ruling)?.keys.contains("F#"), true)
    }

    func testTheShownReadingFollowsTheRulingThroughTheEngine() throws {
        let s = F.settings()
        let raw = F.result()
        s.ruleOut("Ebm", of: raw, from: .topKeys)
        let shown = try XCTUnwrap(PocketState.shownReading(.done(raw), live: .off, page: Pager(), choice: nil, ruling: s.ruling))
        XCTAssertEqual(shown.result.keyInUse?.name, "F#")
        XCTAssertEqual(shown.source, .file)
    }

    func testRulingOutAKeyBelowNumberOneKeepsNumberOne() {
        let s = F.settings()
        let raw = F.result()
        s.ruleOut("F#", of: raw, from: .topKeys)
        let shown = raw.respelled(choice: nil, ruling: s.ruling)
        XCTAssertEqual(shown.keyInUse?.name, "Ebm")
        XCTAssertEqual(names(shown.keys), ["Ebm", "Bbm", "Bb"])
    }

    func testRulingOutOneAfterAnotherAccumulates() {
        let s = F.settings()
        let raw = F.result()
        s.ruleOut("Ebm", of: raw, from: .topKeys)
        let once = raw.respelled(choice: nil, ruling: s.ruling)
        s.ruleOut("F#", of: once, from: .topKeys)
        let twice = raw.respelled(choice: nil, ruling: s.ruling)
        XCTAssertEqual(twice.ruledOut, KeyRanking.bit(F.ebm) | KeyRanking.bit(F.fSharp))
        XCTAssertEqual(names(twice.keys), ["Bbm", "Bb", "Eb"])
        XCTAssertEqual(twice.ruledOutNames.count, 2)
    }

    func testReadingWithNoRankingCannotHaveAKeyRuledOut() {
        let s = F.settings()
        XCTAssertFalse(s.ruleOut("Ebm", of: F.result(ranking: nil), from: .topKeys))
        XCTAssertNil(s.ruling)
    }

    func testANameThatIsNoKeyOrAKeyAlreadyOutChangesNothing() {
        let s = F.settings()
        let raw = F.result()
        XCTAssertFalse(s.ruleOut("H#", of: raw, from: .topKeys))
        XCTAssertNil(s.ruling)
        XCTAssertTrue(s.ruleOut("Ebm", of: raw, from: .topKeys))
        let shown = raw.respelled(choice: nil, ruling: s.ruling)
        XCTAssertFalse(s.ruleOut("Ebm", of: shown, from: .topKeys))
        XCTAssertEqual(s.ruling?.mask, KeyRanking.bit(F.ebm))
    }

    func testNeverRulesOutDownToFewerThanThreeKeys() {
        let s = F.settings()
        let raw = F.result()
        for k in 0..<24 { s.ruleOut(KeyRanking.name(k), of: raw.respelled(choice: nil, ruling: s.ruling), from: .topKeys) }
        XCTAssertEqual(s.ruling?.mask.nonzeroBitCount, KeyRanking.mostRuledOut)
        XCTAssertEqual(raw.respelled(choice: nil, ruling: s.ruling).keys.count, 3)
    }

    func testAnotherFileNeverInheritsTheRuling() {
        let s = F.settings()
        s.ruleOut("Ebm", of: F.result(), from: .topKeys)
        let other = F.result(file: URL(fileURLWithPath: "/x/Beats/Beat B.wav"), name: "Beat B.wav")
        XCTAssertEqual(other.respelled(choice: nil, ruling: s.ruling).keyInUse?.name, "Ebm")
        XCTAssertEqual(other.respelled(choice: nil, ruling: s.ruling).ruledOut, 0)
    }

    func testANewLiveSongDropsTheRuling() {
        let s = F.settings(), m = FaceplateModel()
        let song = LiveSession.songFile(3)
        let live = F.result(file: song, name: "LIVE")
        s.ruleOut("Ebm", of: live, from: .topKeys)
        XCTAssertEqual(live.respelled(choice: nil, ruling: s.ruling).keyInUse?.name, "F#")
        for why in ["new song", "gap reset", "audio boundary", "player title changed"] {
            s.ruleOut("Ebm", of: live, from: .topKeys)
            m.songChanged(LiveSongChange(from: song, to: LiveSession.songFile(4), why: why), spelling: s)
            XCTAssertNil(s.ruling, why)
        }
        XCTAssertEqual(live.respelled(choice: nil, ruling: s.ruling).keyInUse?.name, "Ebm")
    }

    func testNowHearingComparesTheKeyInUseNotTheDetectorsNumberOne() {
        let song = LiveSession.songFile(1)
        let ruled = RuleOutFixture.ranking([F.ebm: 60, F.fSharp: 30, F.bbm: 6])
        let flipped = RuleOutFixture.ranking([F.fSharp: 60, F.ebm: 30, F.bbm: 6])
        let s = F.settings()
        let held = F.result(file: song, name: "LIVE", ranking: ruled)
        s.ruleOut("Ebm", of: held, from: .topKeys)
        var session = LiveSession()
        session.begin(why: "test")
        session.feed(.reading(held))
        session.setHold(true)
        session.feed(.reading(F.result(file: song, name: "LIVE", ranking: flipped)))
        XCTAssertEqual(session.heldNote(), "HELD · NOW HEARING F#", "no ruling: the detector's number one changed")
        XCTAssertNil(session.heldNote(ruling: s.ruling), "F# is the key in use before and after, Ebm is ruled out")
        session.feed(.reading(F.result(file: song, name: "LIVE", ranking: RuleOutFixture.ranking([F.bbm: 60, F.fSharp: 30, F.ebm: 6]))))
        XCTAssertEqual(session.heldNote(ruling: s.ruling), "HELD · NOW HEARING Bbm")
    }

    func recentsDefaults() -> UserDefaults {
        let name = TestPrefs.name("beatkey-ruleout-")
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    func testARecentReadingReopensWithItsRankingSoAKeyCanBeRuledOut() throws {
        let d = recentsDefaults()
        RecentStore(defaults: d).record(F.result())
        let reopened = try XCTUnwrap(RecentStore(defaults: d).readings.first?.result)
        XCTAssertEqual(reopened.ranking, F.beatRanking)
        let s = F.settings()
        XCTAssertTrue(s.ruleOut("Ebm", of: reopened, from: .topKeys))
        XCTAssertEqual(reopened.respelled(choice: nil, ruling: s.ruling).keyInUse?.name, "F#")
    }

    func testARecentReadingSavedBeforeRankingsStillLoadsAndOptionClickLogsTheError() throws {
        var lines: [String] = []
        AppLog.sink = { lines.append($0) }
        defer { AppLog.sink = nil }
        let d = recentsDefaults()
        let old = Data(#"[{"path":"/x/Beats/Beat A.wav","name":"Beat A.wav","bpm":"128.0","keys":[{"name":"Ebm","percent":86}],"date":0}]"#.utf8)
        d.set(old, forKey: RecentStore.key)
        let store = RecentStore(defaults: d)
        let reopened = try XCTUnwrap(store.readings.first?.result)
        XCTAssertNil(reopened.ranking)
        XCTAssertEqual(reopened.keys.first?.0, "Ebm")
        XCTAssertFalse(F.settings().ruleOut("Ebm", of: reopened, from: .topKeys))
        XCTAssertTrue(lines.contains { $0.contains("ERROR ruleout:") && $0.contains("carries no ranking") }, lines.joined(separator: "\n"))
        XCTAssertNil(d.data(forKey: RecentStore.unreadableKey))
    }

    func testARankingThatIsNotARankingFailsTheRecentsLoudAndIsKeptAside() {
        var lines: [String] = []
        AppLog.sink = { lines.append($0) }
        defer { AppLog.sink = nil }
        let d = recentsDefaults()
        let bad = Data(#"[{"path":"/x/a.wav","name":"a.wav","keys":[],"ranking":[{"key":0,"share":1}],"date":0}]"#.utf8)
        d.set(bad, forKey: RecentStore.key)
        XCTAssertTrue(RecentStore(defaults: d).readings.isEmpty)
        XCTAssertTrue(lines.contains { $0.contains("recent readings") && $0.contains("could not be read") })
        XCTAssertEqual(d.data(forKey: RecentStore.unreadableKey), bad)
    }

    func testALiveSongsRecentEntryKeepsItsRanking() {
        let song = Date(timeIntervalSince1970: 1_000)
        var log = SongLog(started: song)
        log.feed(F.result(file: LiveSession.songFile(1), name: "LIVE"), secs: 60)
        XCTAssertEqual(log.entry()?.ranking, F.beatRanking)
    }

    func testASongWhoseLockedKeyWasRuledOutIsNotSavedUnderThatKey() throws {
        var log = SongLog(started: Date(timeIntervalSince1970: 1_000))
        var locked = F.result(file: LiveSession.songFile(1), name: "LIVE")
        locked.keyLocked = true
        log.feed(locked, secs: 20)
        XCTAssertEqual(log.entry()?.keys.first?.0, "Ebm")
        let mask = KeyRanking.bit(F.ebm)
        var after = locked
        after.keys = F.beatRanking.choices(mask)
        after.ruledOut = mask
        after.keyLocked = false
        log.feed(after, secs: 20)
        let saved = try XCTUnwrap(log.entry())
        XCTAssertEqual(saved.keys.first?.0, after.keys.first?.0)
        XCTAssertNotEqual(saved.keys.first?.0, "Ebm")
        XCTAssertEqual(saved.keyLocked, false)
    }

    func testAFileRulingSurvivesALiveSongChange() {
        let s = F.settings(), m = FaceplateModel()
        s.ruleOut("Ebm", of: F.result(), from: .topKeys)
        m.songChanged(LiveSongChange(from: LiveSession.songFile(1), to: LiveSession.songFile(2), why: "new song"), spelling: s)
        XCTAssertNotNil(s.ruling)
    }

    func testRenamingTheFileCarriesTheRulingWithIt() {
        let s = F.settings()
        let raw = F.result()
        s.ruleOut("Ebm", of: raw, from: .topKeys)
        let to = URL(fileURLWithPath: "/x/Beats/Beat A (128 Ebm).wav")
        s.moved(from: F.beat, to: to)
        let moved = raw.moved(to: to)
        XCTAssertEqual(moved.respelled(choice: nil, ruling: s.ruling).keyInUse?.name, "F#")
    }

    func testBringingTheKeysBackRestoresTheDetectorsList() {
        let s = F.settings()
        let raw = F.result()
        s.ruleOut("Ebm", of: raw, from: .topKeys)
        XCTAssertTrue(s.clearRuling(from: .reset))
        XCTAssertNil(s.ruling)
        let back = raw.respelled(choice: nil, ruling: s.ruling)
        XCTAssertEqual(back.keys.map { $0.0 }, ["Ebm", "F#", "Bbm"])
        XCTAssertEqual(back.ruledOut, 0)
        XCTAssertFalse(s.clearRuling(from: .reset))
    }

    func testTheFaceActionsRuleOutAndBringBack() {
        let s = F.settings()
        let a = PocketActions().pinning(s)
        let raw = F.result()
        a.ruleOut("Ebm", raw, .topKeys)
        XCTAssertEqual(s.ruling?.mask, KeyRanking.bit(F.ebm))
        a.clearRuledOut(raw, .reset)
        XCTAssertNil(s.ruling)
    }

    func testRulingOutThePinnedKeyReleasesThePin() {
        let s = F.settings()
        let raw = F.result()
        s.setManualKey("F#", of: raw, from: .topKeys)
        XCTAssertNotNil(s.manualKey)
        s.ruleOut("F#", of: raw.respelled(choice: s.manualKey), from: .topKeys)
        XCTAssertNil(s.manualKey)
        XCTAssertEqual(raw.respelled(choice: s.manualKey, ruling: s.ruling).keyInUse?.name, "Ebm")
    }

    func testAPinOnAnotherKeyStaysWhenAKeyIsRuledOut() {
        let s = F.settings()
        let raw = F.result()
        s.setManualKey("Bbm", of: raw, from: .topKeys)
        s.ruleOut("Ebm", of: raw.respelled(choice: s.manualKey), from: .topKeys)
        let shown = raw.respelled(choice: s.manualKey, ruling: s.ruling)
        XCTAssertEqual(shown.keyInUse?.name, "Bbm")
        XCTAssertEqual(names(shown.keys), ["F#", "Bbm", "Bb"])
    }

    func testTheLockLampStartsOverOnTheNewNumberOne() {
        let s = F.settings()
        let song = LiveSession.songFile(1)
        let live = F.result(file: song, name: "LIVE")
        var session = LiveSession()
        session.begin(why: "test")
        for _ in 0..<KeyLock.readings { session.feed(.reading(live)) }
        XCTAssertEqual(session.current.result?.keyLocked, true)
        s.ruleOut("Ebm", of: live, from: .topKeys)
        session.feed(.reading(live), ruling: s.ruling)
        XCTAssertEqual(session.current.result?.keyLocked, false, "F# has not been the top key for ten seconds")
        let shown = live.respelled(choice: nil, ruling: s.ruling)
        XCTAssertEqual(Lamp.of(shown), .unsure)
        for _ in 1..<KeyLock.readings { session.feed(.reading(live), ruling: s.ruling) }
        XCTAssertEqual(session.current.result?.keyLocked, true)
    }

    func lockedListen() -> (session: LiveSession, live: Result) {
        let live = F.result(file: LiveSession.songFile(1), name: "LIVE")
        var session = LiveSession()
        session.begin(why: "test")
        for _ in 0..<KeyLock.readings { session.feed(.reading(live)) }
        return (session, live)
    }

    func screen(_ state: LiveState) -> (key: String?, lamp: Lamp?, status: String?) {
        guard case .result(let r, _, _, _, let o)? = Faceplate.liveReadout(state, source: "Mic", factor: .one) else { return (nil, nil, nil) }
        return (r.keyInUse?.name, o.live?.lamp, o.live?.status)
    }

    func menuBar(_ state: LiveState, _ s: SpellingSettings) -> MenuBarReadout? {
        MenuBarReadout.of(live: state, source: "Mic", factor: .one, choice: nil, ruling: s.ruling)
    }

    func testRulingOutALockedKeyThatStandsStillShowsTheNextOneUnsure() {
        let s = SpellingSettings.shared
        s.ruling = nil
        defer { s.ruling = nil }
        let (locked, live) = lockedListen()
        var stopped = locked, held = locked
        held.setHold(true)
        stopped.end(why: "test")
        for state in [stopped.state, held.state] {
            XCTAssertEqual(screen(state).status, "LOCKED 86%")
            s.ruleOut("Ebm", of: live, from: .topKeys)
            XCTAssertEqual(screen(state).key, "F#")
            XCTAssertEqual(screen(state).lamp, .unsure)
            XCTAssertEqual(screen(state).status, "UNSURE · F# 64 · Bbm 25 · Bb 6")
            XCTAssertNil(menuBar(state, s)?.text)
            XCTAssertEqual(menuBar(state, s)?.lamp, .unsure)
            s.ruling = nil
            XCTAssertEqual(screen(state).key, "Ebm")
            XCTAssertEqual(screen(state).lamp, .locked)
            XCTAssertEqual(menuBar(state, s)?.text, "Ebm 128.0")
        }
    }

    func testRulingOutANextKeyLeavesTheLockAlone() {
        let s = SpellingSettings.shared
        s.ruling = nil
        defer { s.ruling = nil }
        let (session, live) = lockedListen()
        s.ruleOut("F#", of: live, from: .topKeys)
        XCTAssertEqual(screen(session.state).key, "Ebm")
        XCTAssertEqual(screen(session.state).lamp, .locked)
    }

    func testAReopenedListenIsUnsureOnceItsKeyIsRuledOutAndAFileIsJudgedByItsPercent() {
        var song = F.result(file: SongLog.file(Date(timeIntervalSince1970: 1_000)))
        song.keyLocked = true
        for (r, lamp) in [(song, Lamp.unsure), (F.result(file: F.beat), Lamp.locked)] {
            let s = F.settings()
            s.ruleOut("Ebm", of: r, from: .topKeys)
            XCTAssertEqual(Lamp.of(r.respelled(choice: nil, ruling: s.ruling)), lamp)
        }
    }

    func testOptionClickRulesOutAndAPlainClickPins() {
        var ruled: [String] = [], pinned: [String] = [], cleared = 0
        let t = TopKeys(keys: [("Ebm", 86), ("F#", 9), ("Bbm", 4)],
                        onChoose: { pinned.append($0) }, onClear: { cleared += 1 }, onRuleOut: { ruled.append($0) })
        t.click("F#", pinned: false, option: true)
        t.click("Ebm", pinned: false, option: false)
        t.click("Bbm", pinned: true, option: false)
        t.click("Bbm", pinned: true, option: true)
        XCTAssertEqual(ruled, ["F#", "Bbm"])
        XCTAssertEqual(pinned, ["Ebm"])
        XCTAssertEqual(cleared, 1)
    }

    func testWithoutARankingOptionClickIsAPlainClick() {
        var pinned: [String] = []
        let t = TopKeys(keys: [("Ebm", 86)], onChoose: { pinned.append($0) }, onRuleOut: nil)
        t.click("Ebm", pinned: false, option: true)
        XCTAssertEqual(pinned, ["Ebm"])
        var state = PocketState()
        state.readout = .result(F.result(ranking: nil), page: nil, download: true, options: ResultOptions())
        XCTAssertNil(KeyStrip.topKeys(state, actions: PocketActions()).onRuleOut)
        state.readout = .result(F.result(), page: nil, download: true, options: ResultOptions())
        XCTAssertNotNil(KeyStrip.topKeys(state, actions: PocketActions()).onRuleOut)
    }

    func testTheHelpTipsSayHowToRuleOutAndComeBack() {
        XCTAssertTrue(HelpText.topKeys.body.contains("Option-click"))
        XCTAssertLessThanOrEqual(HelpText.topKeys.body.count, 60)
        XCTAssertTrue(HelpText.ruledOut.body.contains("back"))
        XCTAssertTrue(HelpText.all.contains(HelpText.ruledOut))
    }

    private func coreReading(ruled: UInt32 = 0) -> bk_reading {
        var r = bk_reading()
        let ranking = F.beatRanking
        r.has_ranking = 1
        for (i, e) in ranking.entries.enumerated() {
            withUnsafeMutableBytes(of: &r.rank) { $0.bindMemory(to: Int8.self)[i] = Int8(e.key) }
            withUnsafeMutableBytes(of: &r.share) { $0.bindMemory(to: Double.self)[i] = e.share }
        }
        withUnsafeMutableBytes(of: &r.keys) { raw in
            let keys = raw.bindMemory(to: bk_key.self)
            for (i, name) in ["Ebm", "F#", "Bbm"].enumerated() {
                withUnsafeMutableBytes(of: &keys[i].name) { buf in
                    for (c, byte) in name.utf8.enumerated() { buf[c] = byte }
                    buf[name.utf8.count] = 0
                }
                keys[i].percent = [86, 9, 3.5][i]
            }
        }
        r.ruled_out = ruled
        return r
    }

    func testTheCoreReadingCarriesTheRankingIntoTheResult() throws {
        let r = FileReader.result(coreReading(), file: F.beat, midi: false)
        XCTAssertEqual(r.ranking, F.beatRanking)
        var none = coreReading()
        none.has_ranking = 0
        XCTAssertNil(FileReader.result(none, file: F.beat, midi: false).ranking)
    }

    func testTheLiveLineCarriesTheRankingAndTheParserReadsItBack() throws {
        let line = SnapshotLines.reading(coreReading())
        let event = try XCTUnwrap(LiveEvent.parse(line: line, song: LiveSession.songFile(2)))
        guard case .reading(let r) = event else { return XCTFail("not a reading: \(event)") }
        XCTAssertEqual(r.ranking, F.beatRanking)
        XCTAssertEqual(r.keys.first?.0, "Ebm")
        XCTAssertEqual(r.ruledOut, 0)
        guard case .reading(let ruled)? = LiveEvent.parse(line: SnapshotLines.reading(coreReading(ruled: 1 << 7)), song: LiveSession.songFile(2))
        else { return XCTFail("not a reading") }
        XCTAssertEqual(ruled.ruledOut, 1 << 7)
    }

    func testSwiftAndTheCoreNameTheSameKeyForEveryRuling() {
        for mask in [0, 1 << F.ebm, (1 << F.ebm) | (1 << F.fSharp), (1 << F.ebm) | (1 << F.fSharp) | (1 << F.bbm)] as [UInt32] {
            var r = coreReading(ruled: mask)
            let want = F.beatRanking.keyInUse(mask)
            XCTAssertEqual(Int(bk_reading_key(&r)), want, "mask \(String(mask, radix: 2))")
        }
        var all = coreReading(ruled: 0xFFFFFF)
        XCTAssertEqual(bk_reading_key(&all), -1)
        var silent = coreReading()
        withUnsafeMutableBytes(of: &silent.keys) { $0.bindMemory(to: bk_key.self)[0].percent = 0 }
        XCTAssertEqual(bk_reading_key(&silent), -1)
    }

    private func listen(_ pipe: LiveTests.FakePipe) -> LiveController {
        let name = TestPrefs.name("beatkey-tests-")
        let d = UserDefaults(suiteName: name)!
        let was = SpellingSettings.shared.ruling
        let c = LiveController(settings: LiveSettings(defaults: d, systemAvailable: false),
                               launch: { _, _, _ in pipe }, makeCapture: { _ in LiveTests.FakeCapture() })
        addTeardownBlock {
            c.stop()
            SpellingSettings.shared.ruling = was
            d.removePersistentDomain(forName: name)
        }
        c.start()
        return c
    }

    private func liveLine(ruled: UInt32, _ shares: [(Int, Double)]) -> String {
        let rest = (0..<24).filter { k in !shares.contains { $0.0 == k } }
        let all = shares + rest.map { ($0, 0.05) }
        var r = coreReading(ruled: ruled)
        r.has_bpm = 1
        r.bpm = 128
        withUnsafeMutableBytes(of: &r.rank) { b in for (i, e) in all.enumerated() { b[i] = UInt8(e.0) } }
        withUnsafeMutableBytes(of: &r.share) { b in
            let share = b.bindMemory(to: Double.self)
            for (i, e) in all.enumerated() { share[i] = e.1 }
        }
        withUnsafeMutableBytes(of: &r.keys) { raw in
            let keys = raw.bindMemory(to: bk_key.self)
            for i in 0..<3 {
                withUnsafeMutableBytes(of: &keys[i].name) { buf in
                    let name = Array(KeyRanking.name(all[i].0).utf8) + [0]
                    for (c, byte) in name.enumerated() { buf[c] = byte }
                }
                keys[i].percent = all[i].1
            }
        }
        return SnapshotLines.reading(r)
    }

    func testListenTellsTheAnalyzerWhichKeysAreRuledOut() throws {
        let s = SpellingSettings.shared
        s.ruling = nil
        let pipe = LiveTests.FakePipe()
        let c = listen(pipe)
        c.receive(SnapshotLines.reading(coreReading()))
        let r = try XCTUnwrap(c.state.result)
        s.ruleOut("Ebm", of: r, from: .topKeys)
        XCTAssertEqual(pipe.ruledOut.last, KeyRanking.bit(F.ebm))
        s.ruleOut("F#", of: r.respelled(choice: nil, ruling: s.ruling), from: .topKeys)
        XCTAssertEqual(pipe.ruledOut.last, KeyRanking.bit(F.ebm) | KeyRanking.bit(F.fSharp))
        s.clearRuling(from: .reset)
        XCTAssertEqual(pipe.ruledOut.last, 0)
        s.ruleOut("Ebm", of: F.result(), from: .topKeys)
        XCTAssertEqual(pipe.ruledOut.last, 0, "a file's ruled-out key is not Listen's")
    }

    func testTheNextKeyStaysTheAnalyzersOneAndTurnsGreenWhileTheOthersTradePlaces() throws {
        let s = SpellingSettings.shared
        s.ruling = nil
        let c = listen(LiveTests.FakePipe())
        c.receive(SnapshotLines.reading(coreReading()))
        s.ruleOut("Ebm", of: try XCTUnwrap(c.state.result), from: .topKeys)
        let mask = KeyRanking.bit(F.ebm)
        for i in 0..<KeyLock.readings {
            let (a, b) = i % 2 == 0 ? (21.0, 20.0) : (20.0, 21.0)
            c.receive(liveLine(ruled: mask, [(F.fSharp, a), (F.ebm, 50), (F.bbm, b)]))
            let shown = try XCTUnwrap(c.state.result).respelled()
            XCTAssertEqual(names(shown.keys).first, "F#", "reading \(i)")
            XCTAssertFalse(names(shown.keys).contains("Ebm"))
        }
        let green = try XCTUnwrap(c.state.result).respelled()
        XCTAssertEqual(green.keyLocked, true)
        XCTAssertEqual(screen(c.state).lamp, .locked)
        XCTAssertEqual(screen(c.state).status, "LOCKED \(green.keys[0].1)%")
        XCTAssertEqual(menuBar(c.state, s)?.text, "F# 128.0")
    }

    func testBringingTheKeysBackOnAHeldReadingPutsTheStrongestFirstAgain() throws {
        let s = SpellingSettings.shared
        s.ruling = nil
        let c = listen(LiveTests.FakePipe())
        c.receive(SnapshotLines.reading(coreReading()))
        s.ruleOut("Ebm", of: try XCTUnwrap(c.state.result), from: .topKeys)
        let mask = KeyRanking.bit(F.ebm)
        for _ in 0..<KeyLock.readings { c.receive(liveLine(ruled: mask, [(F.fSharp, 20), (F.ebm, 50), (F.bbm, 21)])) }
        c.setHold(true)
        s.clearRuling(from: .reset)
        let shown = try XCTUnwrap(c.state.result).respelled()
        XCTAssertEqual(names(shown.keys), ["Ebm", "Bbm", "F#"])
        XCTAssertEqual(shown.ruledOut, 0)
        XCTAssertEqual(shown.keyLocked, false, "the five readings were F#'s")
    }

    private func ruledListen() throws -> (LiveController, LiveTests.FakePipe, FaceplateModel) {
        SpellingSettings.shared.ruling = nil
        let pipe = LiveTests.FakePipe()
        let c = listen(pipe)
        let m = FaceplateModel()
        m.follow(c)
        c.receive(SnapshotLines.reading(coreReading()))
        SpellingSettings.shared.ruleOut("Ebm", of: try XCTUnwrap(c.state.result), from: .topKeys)
        c.receive(liveLine(ruled: KeyRanking.bit(F.ebm), [(F.fSharp, 20), (F.ebm, 50), (F.bbm, 21)]))
        XCTAssertEqual(try XCTUnwrap(c.state.result).respelled().keyInUse?.name, "F#")
        return (c, pipe, m)
    }

    func testStopKeepsTheKeyThatStoodAndTheRuledOutOneAway() throws {
        let (c, _, m) = try ruledListen()
        let before = try XCTUnwrap(c.state.result).respelled()
        c.stop()
        let shown = try XCTUnwrap(PocketState.shownReading(.idle, live: c.state, page: m.pager)?.result)
        XCTAssertEqual(shown.keyInUse?.name, "F#")
        XCTAssertEqual(names(shown.keys), names(before.keys))
        XCTAssertEqual(shown.ruledOut, KeyRanking.bit(F.ebm))
        XCTAssertEqual(SendPayload(shown).key, "F#")
        XCTAssertTrue(SpellingSettings.shared.clearRuling(from: .reset), "RULED OUT can still be clicked")
        XCTAssertEqual(try XCTUnwrap(c.state.result).respelled().keyInUse?.name, "Ebm")
    }

    func testAHeldReadingKeepsItsRulingWhenTheNextSongStartsAndTheNextSongHasNone() throws {
        let (c, pipe, m) = try ruledListen()
        XCTAssertTrue(c.setHold(true))
        c.handle(.reset, gen: nil)
        XCTAssertEqual(try XCTUnwrap(c.state.result).respelled().keyInUse?.name, "F#")
        XCTAssertEqual(pipe.ruledOut.last, 0, "the next song starts with every key")
        c.setHold(false)
        c.receive(SnapshotLines.reading(coreReading()))
        XCTAssertEqual(try XCTUnwrap(c.state.result).respelled().keyInUse?.name, "Ebm")
        withExtendedLifetime(m) {}
    }

    func testANewListenAfterAStopStartsWithEveryKey() throws {
        let (c, pipe, m) = try ruledListen()
        c.stop()
        c.start()
        XCTAssertNil(SpellingSettings.shared.ruling)
        XCTAssertEqual(pipe.ruledOut.last ?? 0, 0)
        withExtendedLifetime(m) {}
    }

    func testTheCoreRefusesRulingsItCannotHonour() {
        XCTAssertEqual(bk_ruled_out_valid(0), 1)
        XCTAssertEqual(bk_ruled_out_valid(0x1FFFFF), 1)
        XCTAssertEqual(bk_ruled_out_valid(0x3FFFFF), 0)
        XCTAssertEqual(bk_ruled_out_valid(1 << 24), 0)
    }

    @MainActor
    func testWritesTheBeforeAndAfterPictures() throws {
        guard let dir = ProcessInfo.processInfo.environment["BEATKEY_SNAPSHOT_DIR"] else {
            throw XCTSkip("set BEATKEY_SNAPSHOT_DIR to write the rule-out PNGs")
        }
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        Pocket.snapshot = true
        defer { Pocket.snapshot = false }
        let s = F.settings()
        let raw = F.result()
        func face(_ r: Result) -> some View {
            var state = PocketState()
            state.source = "System Audio"
            state.daw = "Pro Tools"
            state.recents = [Reading(r)]
            state.readout = .result(r, page: nil, download: true, options: ResultOptions(
                factor: .one, tuning: Tuning.meter(12, reference: 440), onCycleTempo: {}))
            return FaceplateFace(state: state, picked: [], url: .constant(""), fieldFocused: .constant(false),
                                 pickFocused: .constant(false), actions: PocketActions().pinning(s))
                .environment(\.palette, Palette(accent: .amber)).environment(\.accent, .amber)
                .environment(\.colorScheme, .dark)
        }
        func write(_ name: String, _ r: Result) throws {
            let renderer = ImageRenderer(content: face(r))
            renderer.scale = 2
            let png = try XCTUnwrap(renderer.nsImage.flatMap { NSBitmapImageRep(data: $0.tiffRepresentation ?? Data()) }?
                .representation(using: .png, properties: [:]))
            try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
        }
        try write("ruleout-before.png", raw.respelled(choice: nil, ruling: nil))
        s.ruleOut("Ebm", of: raw, from: .topKeys)
        try write("ruleout-after.png", raw.respelled(choice: nil, ruling: s.ruling))
        s.ruleOut("F#", of: raw.respelled(choice: nil, ruling: s.ruling), from: .topKeys)
        try write("ruleout-after-two.png", raw.respelled(choice: nil, ruling: s.ruling))
    }
}
