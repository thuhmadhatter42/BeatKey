import AppKit
import Combine
import SwiftUI


final class SpellingSettings: ObservableObject {
    static let shared = SpellingSettings()

    @Published var manualKey: KeyChoice?

    @Published var ruling: KeyRuling?

    var keyState: AnyPublisher<(choice: KeyChoice?, ruling: KeyRuling?), Never> {
        $manualKey.combineLatest($ruling).map { (choice: $0, ruling: $1) }.eraseToAnyPublisher()
    }
}

extension SpellingSettings {
    @discardableResult
    func setManualKey(_ key: String, of result: Result, from source: ManualKeySource) -> Bool {
        guard let k = KeyNames.parse(key) else {
            AppLog.log("ERROR manual key selection: could not resolve \"\(key)\" (from \(source.rawValue)); unchanged")
            return false
        }
        let was = manualKey.flatMap { $0.matches(result) ? KeyChoice.keyName($0.pitchClass, minor: $0.minor) : nil }
        let slot: Int?
        if let m = manualKey, m.matches(result), m.pitchClass == k.pitchClass, m.minor == k.minor {
            slot = m.slot
        } else {
            slot = result.keys.prefix(3).firstIndex { KeyNames.parse($0.0).map { $0.pitchClass == k.pitchClass && $0.minor == k.minor } ?? false }
        }
        let home = result.isLive ? Result.blank : result
        manualKey = KeyChoice(file: home.file, name: home.name, pitchClass: k.pitchClass, minor: k.minor, slot: slot)
        AppLog.log("manual key selection set: \(KeyChoice.keyName(k.pitchClass, minor: k.minor)) from \(source.rawValue)"
                   + (slot.map { " · pinned in slot \($0 + 1)" } ?? " · not in the detector's top 3, no slot (dial and wheel show it)")
                   + (was.map { " (was \($0))" } ?? ""))
        return true
    }

    @discardableResult
    func clearManualKey(of result: Result?, from source: ManualKeySource) -> Bool {
        guard let m = manualKey else {
            AppLog.log("ERROR manual key selection: clear from \(source.rawValue), but none is set")
            return false
        }
        let name = KeyChoice.keyName(m.pitchClass, minor: m.minor)
        if let r = result, !m.matches(r) {
            AppLog.log("ERROR manual key selection: \(name) no longer matches the reading on show (clear from \(source.rawValue))")
        }
        manualKey = nil
        AppLog.log("manual key selection cleared: \(name) from \(source.rawValue); detection resumes")
        return true
    }
}

extension Result {
    func respelled() -> Result { respelled(choice: SpellingSettings.shared.manualKey, ruling: SpellingSettings.shared.ruling) }
}

extension PocketActions {
    func pinning(_ settings: SpellingSettings = .shared) -> PocketActions {
        var a = self
        a.pinKey = { key, result, source in _ = settings.setManualKey(key, of: result, from: source) }
        a.clearPin = { result, source in _ = settings.clearManualKey(of: result, from: source) }
        a.ruleOut = { key, result, source in _ = settings.ruleOut(key, of: result, from: source) }
        a.clearRuledOut = { _, source in _ = settings.clearRuling(from: source) }
        return a
    }

    func appHouse() -> PocketActions {
        var a = self
        a.color = { AccentPanel.shared.toggle() }
        a.report = { MainActor.assumeIsolated { ReportCenter.shared.open() } }   // a click: always the main thread
        return a
    }
}

extension KeyStrip {
    static func topKeys(_ state: PocketState, settings: SpellingSettings) -> TopKeys {
        topKeys(state, actions: PocketActions().pinning(settings))
    }
}

extension HarmonyPanel {
    static func wheel(_ state: PocketState, settings: SpellingSettings) -> KeyWheel {
        wheel(state, actions: PocketActions().pinning(settings))
    }
}

extension Dial {
    func resetManual(_ settings: SpellingSettings) {
        var d = self
        d.actions = actions.pinning(settings)
        d.resetManual()
    }
}

extension HarmonyPrefs {
    init(_ d: DisplaySettings) {
        self.init(quality: d.chordQuality, voicing: d.chordVoicing, bars: d.chordBars, matchKey: d.matchKey)
    }

    func apply(to d: DisplaySettings) {
        if d.chordQuality != quality { d.chordQuality = quality }
        if d.chordVoicing != voicing { d.chordVoicing = voicing }
        if d.chordBars != bars { d.chordBars = bars }
        if d.matchKey != matchKey { d.matchKey = matchKey }
    }
}

extension PocketState {
    static func shownReading(_ state: ViewState, live: LiveState, page: Pager,
                             choice: KeyChoice? = SpellingSettings.shared.manualKey,
                             ruling: KeyRuling? = SpellingSettings.shared.ruling) -> (result: Result, source: ShownSource)? {
        if let r = live.result { return (r.respelled(choice: choice, ruling: ruling), .listen) }
        if live.isActive { return Result.keyOnly(choice).map { ($0, .listen) } }
        if let f = state.fileReading(page: page.index) { return (f.result.respelled(choice: choice, ruling: ruling), .file) }
        return Result.keyOnly(choice).map { ($0, .listen) }
    }

    static func shown(_ state: ViewState, live: LiveState, page: Pager) -> Result? {
        shownReading(state, live: live, page: page)?.result
    }
}

extension PocketActions {
    mutating func wireHarmony(surface: String, engine e: Engine, model m: FaceplateModel, live l: LiveController,
                              display d: DisplaySettings) {
        let shown = { PocketState.shown(e.state, live: l.state, page: m.pager) }
        playChord = { chord in
            let bpm = ChordClip.bpm(shown(), factor: m.tempoFactor)
            AppLog.log("\(surface): chord \(chord.asciiName) played (\(d.chordVoicing.rawValue), \(d.chordBars) bar)")
            NoteSynth.shared.play(chord.notes(d.chordVoicing), seconds: ChordClip.hearSeconds(bars: d.chordBars, bpm: bpm))
        }
        playNote = { midi in
            AppLog.log("\(surface): keyboard note \(PlayToFind.noteName(midi)) played")
            NoteSynth.shared.play(midi: midi)
        }
        chordFile = { chord, key in
            let r = shown()
            let bpm = ChordClip.bpm(r, factor: m.tempoFactor)
            let url = ChordClip.write(chord, voicing: d.chordVoicing, bars: d.chordBars, bpm: bpm, key: key)
            if url != nil { AppLog.log("\(surface): chord \(chord.asciiName) dragged as a MIDI clip") }
            else { AppLog.log("\(surface): chord \(chord.asciiName) MIDI clip could not be written") }
            return url
        }
        chordEnded = { chord, end in
            switch end {
            case .cancelled: AppLog.log("\(surface): chord \(chord.asciiName) drag cancelled with Escape; nothing written")
            case .ownWindow: return
            case .dropped(let at): ChordIn.shared.dropped(ClipChord(notes: chord.notes(d.chordVoicing), bars: d.chordBars), at: at)
            }
        }
        copyChord = { chord, key in
            let ok = ChordClip.copy(chord, voicing: d.chordVoicing, bars: d.chordBars, key: key)
            if ok { ChordIn.shared.copied(ClipChord(notes: chord.notes(d.chordVoicing), bars: d.chordBars)) }
            AppLog.log("\(surface): chord \(chord.asciiName) " + (ok ? "copied as a MIDI clip" : "MIDI clip could not be copied"))
            return ok
        }
        toggleMini = {
            let sp = SpellingSettings.shared
            let changes = Publishers.MergeMany([e.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
                                                l.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
                                                m.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
                                                d.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
                                                sp.objectWillChange.map { _ in () }.eraseToAnyPublisher()])
                .eraseToAnyPublisher()
            MiniController.shared.toggle(source: {
                MiniFeed(key: shown()?.keyInUse?.name, quality: d.chordQuality, voicing: d.chordVoicing)
            }, changes: changes, display: d)
        }
        setHarmony = { p in
            AppLog.log("\(surface): chords \(p.quality.rawValue) \(p.voicing.rawValue) \(p.bars) bar")
            p.apply(to: d)
        }
        pickMatchKey = {
            AppLog.log("\(surface): match to menu")
            let items = KeyChoice.allKeys.enumerated().flatMap { i, k -> [PopupMenu.Item] in
                let item = PopupMenu.Item(title: k, checked: d.matchKey == k) {
                    AppLog.log("\(surface): match to \(k)")
                    d.matchKey = k
                }
                return i == 12 ? [.separator, item] : [item]
            }
            PopupMenu.show(items + [.separator, PopupMenu.Item(title: "None", checked: d.matchKey == nil) { d.matchKey = nil }])
        }
    }
}
