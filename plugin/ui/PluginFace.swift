import AppKit
import SwiftUI

struct FaceRoot: View {
    @ObservedObject var model: FaceModel
    @ObservedObject var settings = FaceSettings.shared

    var body: some View {
        let s = PluginFace.state(model, settings: settings)
        let size = FaceplateFace.pluginSize(advanced: s.advanced)
        FaceplateFace(state: s, picked: [], url: $model.url, fieldFocused: $model.fieldFocused,
                      pickFocused: $model.pickFocused, actions: PluginFace.actions(model, settings: settings))
            .frame(width: size.width, height: size.height)
            .environment(\.palette, Palette(accent: settings.accent, highContrast: false))
            .environment(\.accent, settings.accent)
            .environment(\.highContrast, false)
            .preferredColorScheme(.dark)
            .scaleEffect(settings.scale, anchor: .topLeading)
            .frame(width: (size.width * settings.scale).rounded(), height: (size.height * settings.scale).rounded(), alignment: .topLeading)
    }
}

enum PluginFace {
    static func songFile(_ song: UInt64) -> URL { URL(fileURLWithPath: "/plugin-song-\(song)") }

    static func result(_ s: FaceState) -> Result? {
        guard s.alive, s.hasReading || s.pin != nil else { return nil }
        let keys = KeyConfidence.named(s.top.map { (KeyChoice.autoTuneName($0.name), $0.percent) })
        let raw = s.bpm.map { $0 / s.factor.multiplier }
        let file = songFile(s.song)
        var r = Result(file: file, name: s.file ?? "Track input", bpm: raw.map { String(format: "%.1f", $0) }, keys: keys,
                       bpmExact: s.bpmExact ? raw : nil, tuningCents: s.tuningCents, chroma: s.chroma,
                       keyLocked: s.file != nil || s.clips ? nil : s.sameKey >= KeyLock.readings, ranking: s.ranking)
        r = KeyRuling(file: file, name: r.name, mask: s.ruledOut).applied(to: r)
        if let pin = s.pin, let k = KeyNames.parse(pin) {
            let shown = r.keys
            let slot = shown.prefix(3).firstIndex { KeyNames.parse($0.0).map { $0.pitchClass == k.pitchClass && $0.minor == k.minor } ?? false }
            r.pin = ManualKey(pitchClass: k.pitchClass, minor: k.minor, detected: slot.map { shown[$0].1 }, slot: slot)
        }
        return r
    }

    static func readout(_ s: FaceState, cycle: @escaping () -> Void) -> Readout {
        if !s.alive { return .error("THIS INSTANCE IS CLOSED", download: false, hint: "CLOSE THIS WINDOW AND OPEN IT AGAIN") }
        if !s.status.isEmpty { return .error(s.status, download: false, hint: "REPORT SENDS THE LOG") }
        if s.error { return .error("ANALYSIS STOPPED", download: false, hint: "REPORT SENDS THE LOG") }
        if let r = result(s) {
            let lamp: Lamp = s.stale ? .listening : (Lamp.of(r) ?? .listening)
            let status = s.stale ? "NEW SONG · LISTENING" : (Faceplate.confidenceLine(r) ?? "LISTENING")
            let source = s.file?.uppercased() ?? (s.clips ? "AUDIOSUITE SELECTION" : "TRACK INPUT")
            return .result(r, page: nil, download: false, options: ResultOptions(
                factor: s.factor, tuning: Tuning.meter(r.tuningCents, reference: AutoTuneButton.referencePitch()),
                onCycleTempo: cycle, live: (lamp: lamp, status: status, source: source)))
        }
        if s.clips {
            return s.analyzing ? .working(stage: "analyzing", download: false)
                               : .login("SELECT A CLIP", "THEN PRESS ANALYZE", caption: nil)
        }
        if s.bypass { return .login("BYPASSED", "NOT LISTENING", caption: nil) }
        if s.silent { return .listening(status: "SILENCE · PLAY THE TRACK") }
        return .listening(status: "LISTENING · TRACK INPUT")
    }

    static func status(_ m: FaceModel) -> FaceStatus? {
        if let l = m.line { return FaceStatus(text: l.text, kind: kind(l.kind), detail: l.detail) }
        let st = m.statusText
        if st.1 != .error, !m.state.bypass, let x = MidiOut.line(m.state) { return FaceStatus(text: x.text, kind: kind(x.kind), detail: x.detail) }
        if !st.0.isEmpty { return FaceStatus(text: st.0, kind: kind(st.1)) }
        return nil
    }

    static func kind(_ k: FaceLine.Kind) -> FaceStatus.Kind {
        switch k {
        case .info: return .info
        case .ok: return .ok
        case .error: return .error
        }
    }

    static func state(_ m: FaceModel, settings: FaceSettings) -> PocketState {
        let s = m.state
        var p = PocketState()
        p.surface = s.clips ? .suite : .plugin
        p.readout = readout(s, cycle: { m.setFactor(s.factor.next) })
        p.listening = s.alive && !s.bypass && !s.clips && s.file == nil
        p.source = s.file ?? (s.clips ? "AudioSuite selection" : "Track input")
        p.canAnalyzeSelection = m.canAnalyzeSelection
        p.url = m.url
        p.busy = m.downloading || m.reading
        let host = m.appEnv.host().name
        p.daw = host.isEmpty ? nil : host
        p.recents = settings.downloads.map { path in
            let u = URL(fileURLWithPath: path)
            return Reading(Result(file: u, name: u.lastPathComponent, bpm: nil, keys: []))
        }
        p.advanced = settings.advanced
        p.harmony = settings.harmony
        p.help = settings.help
        p.colorOpen = m.colorOpen
        p.wheelColor = m.colorOpen ? settings.accent : nil
        p.status = status(m)
        p.sessionTempo = s.hostTempo.map(PluginSend.bpmText)
        if m.downloadMenuOpen {
            p.downloadMenu = DownloadMenu(history: settings.placements.picks, canImport: m.hostIsProTools)
        }
        return p
    }

    static func actions(_ m: FaceModel, settings: FaceSettings) -> PocketActions {
        var a = PocketActions()
        a.setFactor = { m.setFactor($0) }
        a.download = { m.downloadPressed() }
        a.pasteAndDownload = { link in m.url = link; m.downloadPressed() }
        a.readClipboard = { FaceModel.clipboardLink() }
        a.importAudio = { m.importAudio() }
        a.analyzeSelection = { m.analyzeSelection() }
        a.pickPlacement = { m.startDownload($0, settings: settings) }
        a.closeDownloadMenu = { m.downloadMenuOpen = false }
        a.openLogin = { m.show("Log in from the Beat Key app.", kind: .info) }
        a.newSong = { m.newSong() }
        a.manualMenu = {
            menu("MANUAL", token: m.token, KeyNames.all.map { k in (k, m.state.pin == k, { m.togglePin(k) }) }
                 + (m.state.pin != nil ? [("Unpin", false, { m.unpin() })] : []))
        }
        a.pinKey = { key, _, _ in m.pin(key) }
        a.clearPin = { _, _ in m.unpin() }
        a.ruleOut = { key, _, _ in m.ruleOut(key) }
        a.clearRuledOut = { _, _ in m.clearRuledOut() }
        a.sendDAW = { m.sendBPM() }
        a.sendAutoTune = { m.sendAutoTune(); return m.line?.kind != .error }
        a.exportMidi = {
            guard let u = MidiOut.write(token: m.token, state: m.state) else {
                m.show("No key or BPM yet.", kind: .error)
                return
            }
            NSWorkspace.shared.activateFileViewerSelecting([u])
            m.show("MIDI saved: \(u.lastPathComponent). Drag it in.", kind: .ok, detail: u.path)
        }
        a.midiDrag = { MidiOut.provider(token: m.token, state: m.state) }
        a.showRecents = {
            menu("RECENT", token: m.token, settings.downloads.map { path in
                (URL(fileURLWithPath: path).lastPathComponent, false, {
                    let u = URL(fileURLWithPath: path)
                    if FileManager.default.fileExists(atPath: path) { NSWorkspace.shared.activateFileViewerSelecting([u]) }
                    else { m.show("Moved or deleted: \(u.lastPathComponent)", kind: .error) }
                })
            })
        }
        a.chordFile = { chord, key in
            let r = result(m.state)
            let bpm = ChordClip.bpm(r, factor: m.state.factor)
            let p = settings.harmony
            let url = ChordClip.write(chord, voicing: p.voicing, bars: p.bars, bpm: bpm, key: key)
            FaceLog.line(m.token, url != nil ? "face: chord \(chord.asciiName) dragged as a MIDI clip"
                                            : "face: chord \(chord.asciiName) MIDI clip could not be written")
            return url
        }
        a.chordEnded = { chord, end in
            switch end {
            case .cancelled: FaceLog.line(m.token, "face: chord \(chord.asciiName) drag cancelled with Escape")
            case .ownWindow: return
            case .dropped(let at):
                let p = settings.harmony
                ChordSend.post(.init(move: .dropped, notes: chord.notes(p.voicing), bars: p.bars, at: at), token: m.token, env: m.appEnv)
            }
        }
        a.copyChord = { chord, key in
            let p = settings.harmony
            let ok = ChordClip.copy(chord, voicing: p.voicing, bars: p.bars, key: key)
            if ok {
                ChordSend.post(.init(move: .copied, notes: chord.notes(p.voicing), bars: p.bars, clipboard: NSPasteboard.general.changeCount),
                               token: m.token, env: m.appEnv)
            }
            FaceLog.line(m.token, ok ? "face: chord \(chord.asciiName) copied as a MIDI clip"
                                     : "face: chord \(chord.asciiName) MIDI clip could not be copied")
            if !ok { m.show("Could not copy \(chord.name) as MIDI.", kind: .error) }
            return ok
        }
        a.setHarmony = { settings.harmony = $0 }
        a.pickMatchKey = {
            menu("MATCH TO", token: m.token, KeyChoice.allKeys.map { k in (k, settings.harmony.matchKey == k, { settings.harmony.matchKey = k }) }
                 + [("None", settings.harmony.matchKey == nil, { settings.harmony.matchKey = nil })])
        }
        a.toggleHelp = { settings.help.toggle() }
        a.toggleAdvanced = { settings.advanced.toggle() }
        a.color = {
            m.colorOpen.toggle()
            FaceLog.line(m.token, "face: COLOR wheel \(m.colorOpen ? "open" : "closed"), \(settings.accent.described)")
        }
        a.pickColor = { settings.set($0, done: $1) }
        a.report = { m.report() }
        return a
    }

    static func menu(_ name: String, token: UInt64, _ items: [(String, Bool, () -> Void)]) {
        guard !items.isEmpty else {
            FaceLog.line(token, "face: \(name) menu has nothing to list; beep")
            NSSound.beep(); return
        }
        let menu = NSMenu()
        let target = MenuTarget(items.map(\.2))
        for (i, it) in items.enumerated() {
            let mi = NSMenuItem(title: it.0, action: #selector(MenuTarget.pick(_:)), keyEquivalent: "")
            mi.target = target
            mi.tag = i
            mi.state = it.1 ? .on : .off
            menu.addItem(mi)
        }
        let at = NSEvent.mouseLocation
        let key = NSApp.keyWindow.map { "\($0.className)" } ?? "none"
        FaceLog.line(token, "face: \(name) menu up (\(items.count) items) at \(Int(at.x)),\(Int(at.y)); key window \(key), app active \(NSApp.isActive)")
        let picked = menu.popUp(positioning: nil, at: at, in: nil)
        FaceLog.line(token, "face: \(name) menu closed: \(picked ? "picked \(target.picked.map { items[$0].0 } ?? "?")" : "nothing picked")")
        withExtendedLifetime(target) {}
    }

    private final class MenuTarget: NSObject {
        let actions: [() -> Void]
        private(set) var picked: Int?
        init(_ a: [() -> Void]) { actions = a }
        @objc func pick(_ sender: NSMenuItem) { picked = sender.tag; actions[sender.tag]() }
    }
}

extension FaceModel {
    func report() {
        let l = FaceHouse.report(token: token, state: state, version: version)
        show(l.text, kind: l.kind)
    }

    func openPage(_ name: String, _ title: String) {
        if !FaceHouse.open(page: name, title: title, token: token) { show("\(title) missing. Reinstall Beat Key.", kind: .error) }
    }

    func pin(_ name: String) {
        guard state.pin != name else { return }
        togglePin(name)
    }
}
