import AppKit
import SwiftUI

struct PocketActions {
    var setFactor: (TempoFactor) -> Void = { _ in }
    var page: (Int) -> Void = { _ in }
    var download: () -> Void = {}
    var importAudio: () -> Void = {}
    var analyzeSelection: () -> Void = {}
    var pasteAndDownload: (String) -> Void = { _ in }
    var readClipboard: () -> String? = { Clipboard.currentLink() }
    var openLogin: () -> Void = {}
    var toggleListen: () -> Void = {}
    var newSong: () -> Void = {}
    var toggleHold: () -> Void = {}
    var manualMenu: () -> Void = {}
    var pickSource: () -> Void = {}
    var analyzeFile: () -> Void = {}
    var sendDAW: () -> Void = {}
    var sendAutoTune: () -> Bool = { true }
    var exportMidi: () -> Void = {}
    var showRecents: () -> Void = {}
    var playChord: (Chord) -> Void = { _ in }
    var playNote: (Int) -> Void = { _ in }
    var chordFile: (Chord, String?) -> URL? = { _, _ in nil }
    var chordEnded: (Chord, CGRect?, CGPoint) -> Void = { _, _, _ in }
    var copyChord: ((Chord, String?) -> Bool)? = nil
    var setHarmony: (HarmonyPrefs) -> Void = { _ in }
    var pickMatchKey: () -> Void = {}
    var toggleMini: () -> Void = {}
    var openWindow: () -> Void = {}
    var settings: () -> Void = {}
    var toggleHelp: () -> Void = {}
    var toggleAdvanced: () -> Void = {}
    var color: () -> Void = {}
    var pickColor: (Accent, Bool) -> Void = { _, _ in }
    var report: () -> Void = {}
    var pinKey: (_ key: String, _ result: Result, _ source: ManualKeySource) -> Void = { _, _, _ in }
    var clearPin: (_ result: Result?, _ source: ManualKeySource) -> Void = { _, _ in }
    var ruleOut: (_ key: String, _ result: Result, _ source: RuleOutSource) -> Void = { _, _, _ in }
    var clearRuledOut: (_ result: Result, _ source: RuleOutSource) -> Void = { _, _ in }
    var pickFormat: () -> Void = {}
    var pickPlacement: (DownloadPlacement?) -> Void = { _ in }
    var closeDownloadMenu: () -> Void = {}
    var midiDrag: (() -> NSItemProvider)? = nil
}

enum Pocket {
    static var snapshot = false
}

struct PocketView: View {
    let state: PocketState
    var url: Binding<String> = .constant("")
    var fieldFocused: Binding<Bool> = .constant(false)
    var actions = PocketActions()

    var body: some View {
        var s = state
        s.surface = .bar
        return FaceplateFace(state: s, picked: [], url: url, fieldFocused: fieldFocused,
                             pickFocused: .constant(false), actions: actions)
    }
}

extension PocketActions {
    func downloadPressed(_ state: PocketState) {
        if state.needsLogin { openLogin(); return }
        if !state.busy, state.fieldEmpty {
            if let link = readClipboard() { pasteAndDownload(link); return }
            AppLog.log("paste + download: the field is empty and the clipboard holds no link")
        }
        download()
    }
}

extension PocketState {
    var fieldEmpty: Bool { url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    static func downloadTitle(url: String, needsLogin: Bool = false) -> String {
        if needsLogin { return "LOG IN…" }
        return url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "PASTE + DOWNLOAD" : "DOWNLOAD"
    }
    var downloadTitle: String { PocketState.downloadTitle(url: url, needsLogin: needsLogin) }
}

struct DownloadFormatChip: View {
    @Environment(\.palette) private var palette
    let state: PocketState
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: { if !state.busy { action() } else { AppLog.log("face: FORMAT pressed while a job is running; no menu") } }) {
            HStack(spacing: Theme.S.xs) {
                Text(state.downloadFormat.title).captionStyle()
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
            }
            .foregroundColor(state.busy ? palette.a3 : hover ? palette.a1 : palette.a2)
            .frame(height: Theme.H.lg)
            .contentShape(Rectangle())
            .fixedSize()
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { hover = $0 }
        .animation(Theme.Motion.hover, value: hover)
        .pointingHand()
        .nativeHelp("File type DOWNLOAD saves: \(state.downloadFormat.spoken). Click to change")
        .accessibility(label: Text("Download format \(state.downloadFormat.spoken)"))
        .accessibility(hint: Text("Opens a menu: MP3, WAV, M4A or AIFF"))
        .helpTip(HelpText.downloadFormat)
    }
}

struct DownloadCap: View {
    let state: PocketState
    let action: () -> Void
    var body: some View {
        let login = state.needsLogin
        Button(action: action) {
            SSLCapStyle.label(state.downloadTitle).lineLimit(1).frame(maxWidth: .infinity)
        }
        .buttonStyle(SSLCapStyle(ready: state.downloadLit || (login && !state.busy), padding: Theme.S.xs))
        .nativeHelp(help)
        .accessibility(label: Text(login ? "Log in" : state.fieldEmpty ? "Paste and download" : "Download"))
        .accessibility(hint: Text(hint))
        .helpTip(login ? HelpText.login : HelpText.download)
    }

    private var help: String {
        if state.needsLogin { return "Log in" }
        if !state.fieldEmpty { return "Download the link as \(state.downloadFormat.spoken) and read its BPM and key" }
        return "Paste the link on the clipboard and download it"
    }
    private var hint: String {
        if state.needsLogin { return "Opens the login" }
        if !state.fieldEmpty { return "Downloads the link as \(state.downloadFormat.spoken) into Downloads and reads its BPM and key" }
        return "Pastes the link on the clipboard, downloads it and reads its BPM and key"
    }
}

struct ListenCap: View {
    let state: PocketState
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            SSLCapStyle.label("LISTEN").frame(maxWidth: .infinity)
        }
        .buttonStyle(SSLCapStyle(lit: !state.busy))
        .accessibility(label: Text("Start listening to \(state.source)"))
        .helpTip(HelpText.listen)
    }
}

struct ListenStopCap: View {
    let state: PocketState
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: state.listening ? "stop.fill" : "play.fill")
                .font(.system(size: Theme.T.labelSize, weight: .bold))
                .frame(width: NewSongCap.width)
        }
        .buttonStyle(SSLCapStyle(lit: true, stop: state.listening, padding: 0))
        .accessibility(label: Text(state.listening ? "Stop listening" : "Start listening to \(state.source)"))
        .helpTip(HelpText.listen)
    }
}

struct ListenTransport: View {
    let state: PocketState
    let width: CGFloat
    let toggleListen: () -> Void
    let toggleHold: () -> Void
    let newSong: () -> Void
    var body: some View {
        if state.listening || state.held {
            HStack(spacing: (width - 3 * NewSongCap.width) / 2) {
                ListenStopCap(state: state, action: toggleListen)
                HoldCap(state: state, action: toggleHold)
                NewSongCap(lit: state.listening, keys: state.newSongKeys, action: newSong)
            }
            .frame(width: width)
        } else {
            ListenCap(state: state, action: toggleListen).frame(width: width)
        }
    }
}

struct NewSongCap: View {
    let lit: Bool
    var keys: String? = nil
    static let width: CGFloat = 34
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "arrow.counterclockwise")
                .font(.system(size: Theme.T.labelSize, weight: .bold))
                .frame(width: NewSongCap.width)
        }
        .buttonStyle(SSLCapStyle(ready: lit, padding: 0))
        .nativeHelp("New song · reset")
        .accessibility(label: Text("New song: reset listening"))
        .accessibility(hint: Text("Drops what was heard and the lock, and listens again"
                                  + (keys.map { ". Shortcut \($0)" } ?? "")))
        .helpTip(HelpText.reset)
    }
}

struct HoldCap: View {
    let state: PocketState
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: "pause.fill")
                .font(.system(size: Theme.T.labelSize, weight: .bold))
                .frame(width: NewSongCap.width)
        }
        .buttonStyle(SSLCapStyle(on: state.held, ready: state.canHold, padding: 0))
        .nativeHelp(state.held ? "Release: follow the music again" : "Hold: freeze the reading on show")
        .accessibility(label: Text(state.held ? "Release hold" : "Hold reading"))
        .accessibility(hint: Text("Freezes the reading on show while listening carries on. Press again to follow the music"))
        .accessibility(addTraits: state.held ? .isSelected : [])
        .helpTip(HelpText.hold)
    }
}

struct ActionCap: View {
    let title: String
    let ready: Bool
    let label: String
    var padding: CGFloat = 2
    var whenDim: (() -> Void)? = nil
    let action: () -> Void
    var body: some View {
        Button(action: { ready ? action() : (whenDim ?? { AppLog.log("face: \(label) clicked while dim; nothing done") })() }) {
            SSLCapStyle.label(title).lineLimit(1).minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(SSLCapStyle(ready: ready, padding: padding))
        .accessibility(label: Text(label))
    }
}

struct SendDAWCap: View {
    let state: PocketState
    let action: () -> Void
    var body: some View {
        let daw = state.daw.map { "SEND TO \($0.uppercased())" } ?? "SEND TO DAW"
        ActionCap(title: daw, ready: state.canSend, label: daw.capitalized, whenDim: action, action: action)
            .helpTip(HelpText.sendDAW)
    }
}

struct AutoTuneCap: View {
    let state: PocketState
    let send: () -> Bool
    @State private var flash: String?
    var body: some View {
        ActionCap(title: flash ?? "SEND TO AUTO-TUNE", ready: state.canAutoTune, label: "Send key to Auto-Tune") {
            let ok = send()
            flash = ok ? "SENT TO AUTO-TUNE ✓" : "AUTO-TUNE: NOT SENT"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { flash = nil }
        }
        .helpTip(HelpText.autoTune)
    }
}

struct ExportMidiCap: View {
    let state: PocketState
    let action: () -> Void
    var drag: (() -> NSItemProvider)? = nil
    var body: some View {
        if let drag {
            cap.onDrag(drag)
        } else {
            cap
        }
    }
    private var cap: some View {
        ActionCap(title: "EXPORT MIDI", ready: state.canSend, label: "Export MIDI tempo and key file", action: action)
            .helpTip(HelpText.exportMidi)
    }
}

struct KeyGlyph: View {
    @Environment(\.palette) private var palette
    var color: Color? = nil
    var body: some View {
        KeyGlyphShape().fill(color ?? palette.amber, style: FillStyle(eoFill: true))
    }
}

struct KeyGlyphShape: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        let h = rect.height, w = rect.width
        let d = h
        let head = CGRect(x: rect.minX, y: rect.minY, width: d, height: d)
        p.addEllipse(in: head)
        p.addEllipse(in: head.insetBy(dx: d * 0.17, dy: d * 0.17))
        p.addEllipse(in: head.insetBy(dx: d * 0.36, dy: d * 0.36))
        let shaftH = max(1.5, h * 0.2)
        let sy = rect.minY + h * 0.38
        let sx = rect.minX + d * 0.9
        p.addRect(CGRect(x: sx, y: sy, width: w - (sx - rect.minX) - h * 0.12, height: shaftH))
        p.move(to: CGPoint(x: rect.maxX - h * 0.14, y: sy))
        p.addLine(to: CGPoint(x: rect.maxX, y: sy + shaftH / 2))
        p.addLine(to: CGPoint(x: rect.maxX - h * 0.14, y: sy + shaftH))
        p.closeSubpath()
        let tw = max(1, h * 0.12)
        let teeth: [CGFloat] = [0.30, 0.20, 0.36, 0.24]
        for (i, t) in teeth.enumerated() {
            let x = sx + (w - (sx - rect.minX)) * (0.22 + CGFloat(i) * 0.16)
            p.addRect(CGRect(x: x, y: sy + shaftH - 0.2, width: tw, height: h * t))
        }
        return p
    }
}

struct KeyStrip: View {
    @Environment(\.palette) private var palette
    let state: PocketState
    var onManual: (() -> Void)? = nil
    var keyboardHeight: CGFloat = FaceplateFace.keyboardHeight(.app)
    var actions = PocketActions()
    static let ruleRowHeight: CGFloat = Theme.H.sm
    static let topKeysHeight: CGFloat = 33
    static let scaleHeight: CGFloat = 16
    static func height(keyboard: CGFloat) -> CGFloat {
        ruleRowHeight + Theme.S.s + topKeysHeight + Theme.S.m + keyboard + Theme.S.s + scaleHeight + Theme.S.s + TuningMeterRow.height
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.S.m) {
                Rectangle().fill(palette.a4).frame(height: 1)
                if let r = state.result, r.ruledOut != 0 {
                    RuledOutChip(count: r.ruledOutNames.count) { actions.clearRuledOut(r, .reset) }
                        .helpTip(HelpText.ruledOut)
                }
                if let manual = onManual {
                    ManualKeyMenu(enabled: true, action: manual).helpTip(HelpText.manual)
                }
            }
            .frame(height: KeyStrip.ruleRowHeight)
            KeyStrip.topKeys(state, actions: actions)
                .helpTip(HelpText.topKeys)
                .frame(height: KeyStrip.topKeysHeight)
                .padding(.top, Theme.S.s)
            NoteKeyboard(scale: state.scale, play: actions.playNote).frame(height: keyboardHeight).helpTip(HelpText.keyboard)
                .padding(.top, Theme.S.m)
            scaleLine.padding(.top, Theme.S.s)
            TuningMeterRow(meter: state.options?.tuning).padding(.top, Theme.S.s)
        }
    }

    static func topKeys(_ state: PocketState, actions: PocketActions) -> TopKeys {
        TopKeys(keys: state.result?.keys ?? [], manual: state.manualKey,
                onChoose: state.result.map { r in { k in actions.pinKey(k, r, .topKeys) } },
                onClear: state.result.map { r in { actions.clearPin(r, .topKeysReset) } },
                onRuleOut: state.result.flatMap { r in r.ranking == nil ? nil : { k in actions.ruleOut(k, r, .topKeys) } })
    }

    private var scaleLine: some View {
        Crossfade(state.scale.map { "\($0.tonicName)\($0.minor ? "m" : "")" } ?? "", alignment: .leading) { _ in
            HStack(alignment: .firstTextBaseline, spacing: Theme.S.m) {
                if let s = state.scale {
                    Text("\(s.tonicName) \(s.minor ? "minor" : "major")").font(Theme.T.value)
                        .foregroundColor(palette.a2)
                    Text(s.spelled.joined(separator: "  ")).font(Theme.T.body)
                        .foregroundColor(palette.a3).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: KeyStrip.scaleHeight)
        .helpTip(HelpText.scale)
        .accessibilityElement(children: .combine)
    }
}

struct TuningMeterRow: View {
    @Environment(\.palette) private var palette
    let meter: TuningMeter?

    static let height: CGFloat = 12
    static let markerWidth: CGFloat = 4
    static let gap: CGFloat = Theme.S.m
    static let textWidth: CGFloat = 108
    static let trackWidth: CGFloat = 72

    var body: some View {
        HStack(spacing: TuningMeterRow.gap) {
            Text("TUNING").captionStyle().foregroundColor(palette.a3).lineLimit(1).fixedSize()
            track.frame(width: TuningMeterRow.trackWidth, height: TuningMeterRow.height)
            Text(meter?.text ?? "—").font(Theme.T.caption.monospacedDigit())
                .foregroundColor(meter == nil ? palette.a3 : palette.a2).lineLimit(1).fixedSize()
                .frame(width: TuningMeterRow.textWidth, alignment: .trailing)
        }
        .frame(maxWidth: .infinity, alignment: .trailing)
        .frame(height: TuningMeterRow.height)
        .accessibilityElement(children: .ignore)
        .accessibility(label: Text(meter?.spoken ?? "Tuning: no reading"))
        .helpTip(HelpText.tuning)
    }

    private var track: some View {
        GeometryReader { g in
            let w = g.size.width, mid = g.size.height / 2
            ZStack(alignment: .topLeading) {
                Capsule().fill(palette.a4).frame(width: w, height: 2).offset(y: mid - 1)
                ForEach([0.25, 0.5, 0.75], id: \.self) { f in
                    Rectangle().fill(f == 0.5 ? palette.a3 : palette.a4)
                        .frame(width: 1, height: f == 0.5 ? 8 : 4)
                        .offset(x: (w * CGFloat(f)).rounded() - 0.5, y: mid - (f == 0.5 ? 4 : 2))
                }
                if let m = meter {
                    RoundedRectangle(cornerRadius: 1.5, style: .continuous).fill(m.inTune ? Theme.green : palette.amber)
                        .frame(width: TuningMeterRow.markerWidth, height: g.size.height)
                        .offset(x: TuningMeterRow.markerX(m.fraction, width: w))
                        .animation(Theme.Motion.value, value: m.cents)
                }
            }
        }
    }

    static func markerX(_ fraction: Double, width: CGFloat) -> CGFloat {
        let f = CGFloat(min(max(fraction, 0), 1))
        return min(max(f * width - markerWidth / 2, 0), max(0, width - markerWidth))
    }
}

struct ManualKeyMenu: View {
    let enabled: Bool
    let action: () -> Void
    static let height: CGFloat = Theme.H.sm

    var body: some View {
        ChipMenuButton(title: "MANUAL", enabled: enabled, action: action)
            .nativeHelp("Set the key by hand: pick it from all 24 keys. It pins that key")
            .accessibility(label: Text("Manual key"))
            .accessibility(hint: Text("Opens a menu of all 24 keys. The pick pins the key"))
    }
}

struct RuledOutChip: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        ChipMenuButton(title: "\(count) RULED OUT", glyph: ManualLook.resetSymbol, action: action)
            .nativeHelp("Bring back the \(count == 1 ? "key" : "\(count) keys") you ruled out")
            .accessibility(label: Text("\(count) \(count == 1 ? "key" : "keys") ruled out"))
            .accessibility(hint: Text("Brings them back"))
    }
}

struct ChipMenuButton: View {
    @Environment(\.palette) private var palette
    let title: String
    var glyph = "chevron.down"
    var enabled = true
    var tracked = true
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.R.cap, style: .continuous)
        Button(action: {
            if enabled { action() } else { AppLog.log("face: \(title) pressed while dimmed (nothing to pick from yet); no menu") }
        }) {
            HStack(spacing: Theme.S.xs) {
                Text(title).font(Theme.T.caption).tracking(tracked ? Theme.T.captionTracking : 0)
                Image(systemName: glyph).font(.system(size: 8, weight: .bold))
            }
            .foregroundColor(enabled ? palette.a2 : palette.a3)
            .padding(.horizontal, Theme.S.s)
            .frame(height: Theme.H.sm)
            .background(shape.fill(hover && enabled ? palette.a4 : palette.a5))
            .overlay(shape.stroke(palette.a4, lineWidth: 1))
            .contentShape(shape)
            .fixedSize()
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { hover = $0 }
        .animation(Theme.Motion.hover, value: hover)
        .pointingHand()
    }
}

struct Dial: View {
    @Environment(\.palette) private var palette
    let state: PocketState
    var actions = PocketActions()

    static let side: CGFloat = 112
    private var side: CGFloat { Dial.side }
    private var keySize: CGFloat { Theme.T.keySize }

    @State private var hovering = false
    @State private var cursorPushed = false
    @Environment(\.manualHoverForced) private var forcedHover

    var manual: Bool { state.manualKey != nil && state.result?.keyInUse != nil }
    var resetting: Bool { manual && (hovering || forcedHover == "dial") }

    var body: some View {
        let lamp = state.lamp
        let manual = self.manual
        let color = manual ? palette.manualWhite : isWorking ? palette.amber : (lamp.map { $0.color(palette.accent) } ?? palette.amber)
        let key = state.result?.keyInUse?.name
        ZStack {
            ForEach(0..<12, id: \.self) { i in
                Capsule().fill(i % 3 == 0 ? palette.a3 : palette.a4)
                    .frame(width: i % 3 == 0 ? 2 : 1.5, height: i % 3 == 0 ? 7 : 5)
                    .offset(y: -(side / 2 - 4.5))
                    .rotationEffect(.degrees(Double(i) * 30))
            }
            Circle().stroke(palette.a5, lineWidth: 5).padding(12)
            if let c = state.confidence {
                Circle().trim(from: 0, to: manual ? 1 : CGFloat(c))
                    .stroke(color, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                    .animation(Theme.Motion.swap, value: lamp)
                    .animation(Theme.Motion.swap, value: manual)
                    .rotationEffect(.degrees(-90))
                    .padding(12)
                    .paletteGlow(HouseGlow.Full.litChip, palette, color: color)
                    .animation(Theme.Motion.value, value: c)
            } else if lamp == .listening {
                ListenArcView(color: color)
            }
            VStack(spacing: Theme.S.xs) {
                keyName(key)
                if manual {
                    Text(ManualLook.word).captionStyle().foregroundColor(palette.manualWhite)
                        .lineLimit(1).fixedSize()
                        .transition(.opacity)
                } else {
                    Crossfade(key != nil ? lamp.map { state.held ? "HELD" : $0.spoken.uppercased() } ?? "KEY" : "KEY") { _ in
                        if let l = lamp, key != nil {
                            HStack(spacing: Theme.S.xs) {
                                LampShape(lamp: l).fill(l.color(palette.accent)).frame(width: 7, height: 7)
                                Text(state.held ? "HELD" : l.spoken.uppercased()).captionStyle()
                                    .foregroundColor(l.textColor(palette.accent)).lineLimit(1).fixedSize()
                            }
                            .helpTip(HelpText.confidence)
                        } else {
                            Text("KEY").captionStyle().foregroundColor(palette.a3)
                        }
                    }
                }
            }
            .frame(width: side - 32)
            .animation(Theme.Motion.swap, value: manual)
        }
        .contentShape(Circle())
        .onHover(perform: hover)
        .onTapGesture { resetManual() }
        .hoverCard(resetting ? HelpText.manualReset : nil)
        .accessibilityElement(children: .ignore)
        .accessibility(label: Text(dialLabel))
        .accessibilityAction(named: Text("Reset manual selection")) { resetManual() }
        .helpTip(HelpText.keyDial)
    }

    private func hover(_ inside: Bool) {
        hovering = inside
        if inside && manual && !cursorPushed { NSCursor.pointingHand.push(); cursorPushed = true }
        if !inside && cursorPushed { NSCursor.pop(); cursorPushed = false }
    }

    func resetManual() {
        guard manual else { return }
        actions.clearPin(state.result, .dialReset)
    }

    private var isWorking: Bool {
        if case .working = state.readout { return true }
        return false
    }

    @ViewBuilder private func keyName(_ key: String?) -> some View {
        let manual = self.manual
        let text = Crossfade(key ?? "--") { k in
            Text(k).font(Theme.face(keySize))
                .foregroundColor(key == nil ? palette.a4 : manual ? palette.manualWhite : palette.a1)
                .lineLimit(1).minimumScaleFactor(0.6)
        }
        if manual {
            ZStack {
                text.opacity(resetting ? 0 : 1)
                Image(systemName: ManualLook.resetSymbol)
                    .font(.system(size: keySize * 0.7, weight: .bold))
                    .foregroundColor(palette.manualWhite)
                    .opacity(resetting ? 1 : 0)
            }
            .animation(Theme.Motion.hover, value: resetting)
        } else {
            text
        }
    }

    var dialLabel: String {
        guard let k = state.result?.keyInUse else { return state.lamp == .listening ? "Listening" : "No key yet" }
        if manual { return "Key \(k.name), selected manually. Click to reset manual selection" }
        return "Key \(k.name), \(k.percent) percent" + (state.lamp.map { ", \($0.spoken)" } ?? "")
            + (state.held ? ", held" : "")
    }
}

struct BPMNumber: View {
    @Environment(\.palette) private var palette
    let text: String?
    let whole: CGFloat
    let fraction: CGFloat
    var reserveFraction = false

    var body: some View {
        Crossfade(text == nil, alignment: .leading) { _ in
            if let t = text {
                let p = Tempo.split(t)
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    Crossfade(p.whole, alignment: .trailing) { w in
                        Text(w).font(Theme.face(whole).monospacedDigit()).tracking(whole * 0.02)
                            .foregroundColor(palette.a1)
                    }
                    if let f = p.fraction {
                        Crossfade(f, alignment: .leading) { f in
                            Text(f).font(Theme.face(fraction).monospacedDigit())
                                .foregroundColor(palette.a2)
                        }
                    } else if reserveFraction {
                        Text(".00").font(Theme.face(fraction).monospacedDigit()).hidden()
                    }
                }
                .lineLimit(1)
                .fixedSize()
            } else {
                Text("---").font(Theme.face(whole).monospacedDigit()).foregroundColor(palette.a4)
                    .lineLimit(1).fixedSize()
            }
        }
    }
}

struct FactorChips: View {
    let factor: TempoFactor
    let enabled: Bool
    let set: (TempoFactor) -> Void

    var body: some View {
        SegmentedChips(options: [TempoFactor.half, .one, .double].map { f in
                           .init(value: f, title: f.label ?? "×1",
                                 spoken: f == .one ? "Normal time" : f == .double ? "Double time" : "Half time")
                       },
                       selected: factor, enabled: enabled, width: .fixed(34), onSelect: set)
            .helpTip(HelpText.tempoFactor)
    }
}

enum ChipWidth: Equatable {
    case fit
    case fixed(CGFloat)
    case fill
}

struct SegmentedChips<V: Hashable>: View {
    @Environment(\.palette) private var palette
    struct Option {
        let value: V
        let title: String
        let spoken: String
    }

    let options: [Option]
    let selected: V?
    var enabled = true
    var width: ChipWidth = .fit
    var marked: V? = nil
    var onSelect: ((V) -> Void)? = nil
    var lit: Set<V>? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.R.cap, style: .continuous)
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                if i > 0 { Rectangle().fill(palette.a4).frame(width: 1) }
                ChipSegment(title: o.title, spoken: o.spoken, on: lit?.contains(o.value) ?? (o.value == selected), enabled: enabled,
                            marked: marked == o.value, width: width,
                            action: onSelect.map { f in { f(o.value) } })
            }
        }
        .frame(height: Theme.H.sm)
        .background(palette.a5)
        .clipShape(shape)
        .overlay(shape.stroke(palette.a4, lineWidth: 1))
        .fixedSize(horizontal: width != .fill, vertical: false)
    }
}

private struct ChipSegment: View {
    @Environment(\.palette) private var palette
    let title: String
    let spoken: String
    let on: Bool
    let enabled: Bool
    let marked: Bool
    let width: ChipWidth
    let action: (() -> Void)?
    @State private var hover = false

    var body: some View {
        let lit = on && enabled
        let face = Text(title).font(Theme.T.caption.monospacedDigit())
            .tracking(title.count > 2 && title.uppercased() == title ? Theme.T.captionTracking : 0)
            .foregroundColor(lit ? palette.ink : enabled ? palette.a2 : palette.a3)
            .lineLimit(1)
            .padding(.horizontal, width == .fit ? Theme.S.s : 0)
            .frame(width: fixed, height: Theme.H.sm)
            .frame(maxWidth: width == .fill ? .infinity : nil)
            .background(lit ? palette.a1 : on ? palette.a4 : (hover && enabled && action != nil ? palette.a4 : Color.clear))
            .overlay(marked ? Rectangle().fill(lit ? palette.ink : palette.a3).frame(width: 10, height: 2)
                                .padding(.bottom, 2) : nil, alignment: .bottom)
        if let act = action {
            Button(action: { if enabled { act() } }) { face.contentShape(Rectangle()) }
                .buttonStyle(PlainButtonStyle())
                .onHover { hover = $0 }
                .animation(Theme.Motion.hover, value: hover)
                .pointingHand()
                .accessibility(label: Text(spoken))
                .accessibility(addTraits: on ? .isSelected : [])
        } else {
            face
        }
    }

    private var fixed: CGFloat? {
        if case .fixed(let w) = width { return w }
        return nil
    }
}

struct LCDChip: View {
    let title: String
    let on: Bool
    var enabled = true
    let label: String
    var width: CGFloat? = nil
    let action: () -> Void
    var body: some View {
        SegmentedChips(options: [.init(value: 0, title: title, spoken: label)], selected: on ? 0 : nil,
                       enabled: enabled, width: width.map { .fixed($0) } ?? .fit, onSelect: { _ in action() })
    }
}

struct PageArrow: View {
    @Environment(\.palette) private var palette
    let glyph: String
    let label: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(glyph).font(Theme.T.value).foregroundColor(palette.a2)
                .frame(width: 16, height: 16).contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .pointingHand()
        .accessibility(label: Text(label))
        .helpTip(glyph == "‹" ? HelpText.prevFile : HelpText.nextFile)
    }
}

struct TopKeys: View {
    @Environment(\.palette) private var palette
    let keys: [(String, Int)]
    var manual: ManualKey? = nil
    var onChoose: ((String) -> Void)? = nil
    var onClear: (() -> Void)? = nil
    var onRuleOut: ((String) -> Void)? = nil

    static func arranged(keys: [(String, Int)], manual: ManualKey?) -> [(name: String, percent: Int, pinned: Bool)] {
        let detector = keys.prefix(3).map { (name: $0.0, percent: $0.1, pinned: false) }
        guard let m = manual, let want = m.slot else { return detector }
        let others = keys.filter { !m.isKey($0.0) }.prefix(2).map { (name: $0.0, percent: $0.1, pinned: false) }
        var out = Array(others)
        let at = min(want, out.count)
        if at != want, !keys.isEmpty {
            ManualKey.logOnce("ERROR manual key selection: pin slot \(want + 1) but the detector lists only \(keys.count) key(s); the pin is shown last")
        }
        out.insert((name: KeyChoice.keyName(m.pitchClass, minor: m.minor), percent: m.detected ?? 0, pinned: true), at: at)
        return out
    }

    static func isManual(_ i: Int, keys: [(String, Int)], manual: ManualKey?) -> Bool {
        let s = arranged(keys: keys, manual: manual)
        return i < s.count && s[i].pinned
    }

    static func label(_ i: Int, keys: [(String, Int)], manual: ManualKey?) -> String? {
        let s = arranged(keys: keys, manual: manual)
        guard i < s.count else { return nil }
        return s[i].pinned ? ManualLook.word : "\(s[i].percent)%"
    }

    static func spoken(keys: [(String, Int)], manual: ManualKey?) -> String {
        let s = arranged(keys: keys, manual: manual)
        guard !s.isEmpty else { return "No keys yet" }
        return "Top keys: " + s.map { $0.pinned ? "\($0.name), selected manually" : "\($0.name) \($0.percent) percent" }
            .joined(separator: ", ")
    }

    func click(_ name: String, pinned: Bool, option: Bool) {
        if option, let rule = onRuleOut { rule(name) }
        else if pinned, let clear = onClear { clear() }
        else { onChoose?(name) }
    }

    static let groupGap: CGFloat = Theme.S.xl
    static let rankGap: CGFloat = Theme.S.xs
    static let percentGap: CGFloat = Theme.S.s

    var body: some View {
        let slots = TopKeys.arranged(keys: keys, manual: manual)
        HStack(alignment: .top, spacing: TopKeys.groupGap) {
            ForEach(0..<3, id: \.self) { i in
                if i < slots.count, onChoose != nil {
                    let slot = slots[i]
                    Button(action: { click(slot.name, pinned: slot.pinned, option: NSEvent.modifierFlags.contains(.option)) }) {
                        cell(i, slot).contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .pointingHand()
                    .nativeHelp((slot.pinned ? "Unpin \(slot.name): the detector decides again" : "Pin \(slot.name) as the key")
                                + (onRuleOut == nil ? "" : ". Option-click rules it out"))
                } else {
                    cell(i, i < slots.count ? slots[i] : nil)
                }
            }
        }
        .liveAnimation(Theme.Motion.value, value: slots.map { $0.percent }, live: !slots.isEmpty)
        .accessibilityElement(children: .ignore)
        .accessibility(label: Text(TopKeys.spoken(keys: keys, manual: manual)))
    }

    private func cell(_ i: Int, _ k: (name: String, percent: Int, pinned: Bool)?) -> some View {
        let first = i == 0
        let isManual = k?.pinned ?? false
        return VStack(alignment: .leading, spacing: Theme.S.s) {
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Text("\(i + 1)").font(Theme.T.caption.monospacedDigit()).foregroundColor(palette.a3)
                    .padding(.trailing, TopKeys.rankGap)
                Crossfade(k?.name ?? " ", alignment: .leading) { name in
                    Text(name).font(Theme.T.title)
                        .foregroundColor(isManual ? palette.manualWhite : first ? palette.a1 : palette.a2)
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                .padding(.trailing, TopKeys.percentGap)
                Crossfade(isManual, alignment: .leading) { m in
                    if m {
                        Text(ManualLook.word).captionStyle().foregroundColor(palette.manualWhite)
                            .lineLimit(1).fixedSize()
                    } else {
                        Color.clear.frame(width: 0, height: 0)
                            .modifier(CountingNumber(value: Double(k?.percent ?? 0), suffix: "%"))
                            .font(Theme.T.value.monospacedDigit())
                            .foregroundColor(first ? palette.a2 : palette.a3)
                            .fixedSize()
                    }
                }
                Spacer(minLength: 0)
            }
            .animation(Theme.Motion.swap, value: k?.name)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.a5)
                    Capsule().fill(first ? palette.a1 : palette.a3)
                        .frame(width: isManual ? 0 : g.size.width * CGFloat(min(100, max(0, k?.percent ?? 0))) / 100)
                }
            }
            .frame(height: 3)
        }
        .frame(maxWidth: .infinity)
        .opacity(k == nil ? 0 : 1)
    }

    static func gaps(width: CGFloat, keys: [(String, Int)]) -> [(own: CGFloat, next: CGFloat?)] {
        let cell = (width - groupGap * 2) / 3
        func w(_ s: String, _ size: CGFloat, _ face: String) -> CGFloat {
            let f = NSFont(name: face, size: size) ?? NSFont.boldSystemFont(ofSize: size)
            return ceil((s as NSString).size(withAttributes: [.font: f]).width)
        }
        return keys.prefix(3).enumerated().map { i, k in
            let used = w("\(i + 1)", Theme.T.captionSize, "HelveticaNeue-Medium") + rankGap
                + w(k.0, Theme.T.titleSize, "HelveticaNeue-Bold") + percentGap
                + w("\(k.1)%", Theme.T.valueSize, "HelveticaNeue-Bold")
            return (own: percentGap, next: i < 2 ? max(0, cell - used) + groupGap : nil)
        }
    }
}

struct NoteKeyboard: View {
    @Environment(\.palette) private var palette
    let scale: Scale?
    var play: (Int) -> Void = { _ in }
    static let middleC = 60
    static let whites = [0, 2, 4, 5, 7, 9, 11]
    static let blacks: [(pc: Int, gap: Int)] = [(1, 1), (3, 2), (6, 4), (8, 5), (10, 6)]

    var body: some View {
        GeometryReader { g in
            let ww = g.size.width / 7, h = g.size.height
            ZStack(alignment: .topLeading) {
                ForEach(0..<7, id: \.self) { i in
                    let pc = NoteKeyboard.whites[i]
                    key(pc, black: false)
                        .frame(width: ww - 2, height: h)
                        .offset(x: CGFloat(i) * ww + 1)
                }
                ForEach(0..<5, id: \.self) { j in
                    let b = NoteKeyboard.blacks[j]
                    key(b.pc, black: true)
                        .frame(width: ww * 0.5, height: h * 0.6)
                        .offset(x: CGFloat(b.gap) * ww - ww * 0.25)
                }
            }
        }
        .animation(Theme.Motion.swap, value: scale)
        .accessibilityElement(children: .ignore)
        .accessibility(label: Text(scale.map { "Scale: " + $0.spelled.joined(separator: ", ") } ?? "No scale yet"))
    }

    private func key(_ pc: Int, black: Bool) -> some View {
        let on = scale?.notes.contains(pc) ?? false
        let tonic = scale?.tonic == pc
        let shape = RoundedRectangle(cornerRadius: Theme.R.cap, style: .continuous)
        let fill: Color = tonic ? palette.a1 : on ? palette.a3 : (black ? Theme.hex(0x070806) : palette.a5)
        return ZStack(alignment: .bottom) {
            shape.fill(fill)
            shape.stroke(on ? Color.clear : palette.a4, lineWidth: 1)
            if !black, let s = scale, on {
                Text(s.name(pc)).font(Theme.T.caption).foregroundColor(palette.ink)
                    .padding(.bottom, Theme.S.xs)
            }
            if tonic {
                Circle().fill(palette.ink).frame(width: 4, height: 4)
                    .padding(.bottom, black ? 6 : 18)
            }
        }
        .background(black ? shape.fill(Theme.hex(0x050604)).padding(-1.5) : nil)
        .contentShape(shape)
        .onTapGesture { play(NoteKeyboard.middleC + pc) }
    }
}

struct SourceField: View {
    @Environment(\.palette) private var palette
    let source: String
    let level: Float
    let listening: Bool
    let action: () -> Void
    static let segments = 12

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.R.well, style: .continuous)
        Button(action: action) {
            HStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: Theme.S.s) {
                    Text("SOURCE").captionStyle().foregroundColor(Theme.textLo).lineLimit(1).fixedSize()
                    Text(source).font(Theme.T.body).foregroundColor(Theme.textHi)
                        .lineLimit(1).truncationMode(.middle).layoutPriority(1)
                }
                Spacer(minLength: Theme.S.s)
                meter
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundColor(palette.a2)
                    .padding(.leading, Theme.S.s)
            }
            .padding(.horizontal, 10)
            .recessedField()
            .contentShape(shape)
        }
        .buttonStyle(PlainButtonStyle())
        .pointingHand()
        .accessibility(label: Text("Listen to: \(source)"))
        .accessibility(hint: Text("Choose System Audio or an input"))
        .helpTip(HelpText.source)
    }

    @Environment(\.liveLevel) private var liveLevel

    @ViewBuilder private var meter: some View {
        if let l = liveLevel, !Pocket.snapshot {
            LiveMeter(level: l, listening: listening, colors: MeterLook.colors(palette).map { NSColor($0) },
                      unlit: MeterLook.unlit(palette), gap: 1)
                .frame(width: LiveMeter.size(gap: 1).width, height: LiveMeter.size(gap: 1).height)
                .accessibility(hidden: true)
        } else {
            MeterSegments(level: level, listening: listening, gap: 1)
        }
    }
}

private struct LiveLevelKey: EnvironmentKey {
    static let defaultValue: LiveLevel? = nil
}

extension EnvironmentValues {
    var liveLevel: LiveLevel? {
        get { self[LiveLevelKey.self] }
        set { self[LiveLevelKey.self] = newValue }
    }
}

struct MeterSegments: View {
    @Environment(\.palette) private var palette
    let level: Float
    let listening: Bool
    let gap: CGFloat

    var body: some View {
        let n = LevelMeter.lit(listening ? level : 0, count: SourceField.segments)
        let colors = MeterLook.colors(palette)
        return HStack(spacing: gap) {
            ForEach(0..<SourceField.segments, id: \.self) { i in
                RoundedRectangle(cornerRadius: MeterLook.radius)
                    .fill(i < n ? colors[i] : colors[i].opacity(MeterLook.unlit(palette)))
                    .frame(width: MeterLook.width, height: MeterLook.height(i))
            }
        }
        .frame(height: MeterLook.height, alignment: .bottom)
        .accessibility(hidden: true)
    }
}

enum MeterLook {
    static let width: CGFloat = 2
    static let height: CGFloat = 18
    static let radius: CGFloat = 1
    static func height(_ i: Int) -> CGFloat { 6 + CGFloat(i) * 0.9 }
    static func y(_ i: Int) -> CGFloat { (height(SourceField.segments - 1) - height(i)) / 2 }
    static func colors(_ palette: Palette) -> [Color] {
        (0..<SourceField.segments).map { i in i >= 10 ? Theme.red : i >= 7 ? palette.amber : Theme.green }
    }
    static func unlit(_ palette: Palette) -> Double { palette.highContrast ? 0.22 : 0.12 }
}

