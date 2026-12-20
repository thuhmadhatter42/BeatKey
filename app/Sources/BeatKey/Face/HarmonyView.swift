import AppKit
import SwiftUI

struct HarmonyPrefs: Equatable {
    var quality: ChordQuality = .triad
    var voicing: Voicing = .root
    var bars = 1
    var matchKey: String? = nil

    init(quality: ChordQuality = .triad, voicing: Voicing = .root, bars: Int = 1, matchKey: String? = nil) {
        self.quality = quality; self.voicing = voicing; self.bars = bars; self.matchKey = matchKey
    }
}

struct ChordHold: Equatable {
    private(set) var isOver = false
    private var frozen: String?

    mutating func enter(showing key: String?) {
        guard !isOver else { return }
        isOver = true
        frozen = key
    }

    mutating func leave() {
        isOver = false
        frozen = nil
    }

    func shown(_ reading: String?) -> String? { isOver ? frozen : reading }
}

struct HarmonyPanel: View {
    @Environment(\.palette) private var palette
    let state: PocketState
    var actions = PocketActions()
    @State private var hold: ChordHold

    static let width: CGFloat = 356

    init(state: PocketState, actions: PocketActions = PocketActions(), hold: ChordHold = ChordHold()) {
        self.state = state
        self.actions = actions
        _hold = State(initialValue: hold)
    }

    private var key: String? { HarmonyPanel.key(state) }
    private var chordKey: String? { HarmonyPanel.chordKey(state, hold: hold) }

    static func chordKey(_ state: PocketState, hold: ChordHold) -> String? { hold.shown(key(state)) }

    static func key(_ state: PocketState) -> String? { state.result?.keyInUse?.name }

    private func pointer(_ p: CGPoint?) {
        if p != nil {
            guard !hold.isOver else { return }
            hold.enter(showing: chordKey)
            AppLog.log("chords: pointer on the chords; they stay on \(chordKey ?? "no key") until it leaves")
        } else if hold.isOver {
            hold.leave()
            AppLog.log("chords: pointer left; chords follow the reading, \(key ?? "no key")")
        }
    }

    private func readingChanged(to new: String?) {
        guard hold.isOver, new != chordKey else { return }
        AppLog.log("chords: reading is now \(new ?? "no key") under the pointer; chords stay on \(chordKey ?? "no key")")
    }
    private var prefs: HarmonyPrefs { state.harmony }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            wheelAndNotes
            Spacer(minLength: Theme.S.s)
            LCDRule()
            Spacer(minLength: Theme.S.s)
            chords
            Spacer(minLength: Theme.S.s)
            LCDRule()
            Spacer(minLength: Theme.S.s)
            MatchToRow(key: key, target: prefs.matchKey, pick: actions.pickMatchKey,
                       set: { k in var p = prefs; p.matchKey = k; actions.setHarmony(p) })
        }
        .padding(.vertical, 14)
        .padding(.horizontal, 13)
        .frame(maxHeight: .infinity, alignment: .top)
        .lcdGlass(radius: Theme.R.well)
    }

    private var wheel: KeyWheel { HarmonyPanel.wheel(state, actions: actions) }

    static func wheel(_ state: PocketState, actions: PocketActions) -> KeyWheel {
        let r = state.result ?? .blank
        return KeyWheel(keys: r.keys, manual: state.manualKey,
                        onChoose: { k in actions.pinKey(k, r, .wheel) },
                        onClear: { actions.clearPin(r, .wheelReset) })
    }

    private var wheelAndNotes: some View {
        HStack(alignment: .top, spacing: Theme.S.l) {
            VStack(alignment: .leading, spacing: Theme.S.s) {
                Text.cap("KEY WHEEL", palette).helpTip(HelpText.keyWheel)
                wheel
                    .frame(width: KeyWheel.side, height: KeyWheel.side)
            }
            if let chroma = state.result?.chroma, chroma.count == 12 {
                VStack(alignment: .leading, spacing: Theme.S.s) {
                    Text.cap("NOTES HEARD", palette)
                    NotesHeard(chroma: chroma, scale: state.scale).frame(height: KeyWheel.side)
                }
                .helpTip(HelpText.notesHeard)
                .frame(maxWidth: .infinity)
            } else {
                Spacer(minLength: 0)
            }
        }
    }

    private var chords: some View {
        let quality = prefs.quality
        let shownKey = chordKey
        let diatonic = shownKey.map { Harmony.diatonic($0, quality: quality) } ?? []
        let borrowed = shownKey.map { Harmony.borrowedRow($0, quality: quality) } ?? []
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.S.m) {
                Text.cap("CHORDS", palette).helpTip(HelpText.chords)
                Spacer(minLength: 0)
                HStack(spacing: Theme.S.s) {
                    SegmentedChips(options: ChordClip.barChoices.map { b in
                                       .init(value: b, title: "\(b)", spoken: "\(b) bar\(b == 1 ? "" : "s") long")
                                   },
                                   selected: prefs.bars, width: .fixed(24),
                                   onSelect: { b in var p = prefs; p.bars = b; actions.setHarmony(p) })
                    Text("BAR").captionStyle().foregroundColor(palette.a3).accessibility(hidden: true)
                }
                .helpTip(HelpText.bars)
                if state.surface.showsMini {
                    LCDChip(title: "MINI", on: state.miniOpen, label: state.miniOpen ? "Close Beat Key Mini" : "Open Beat Key Mini",
                            action: actions.toggleMini)
                        .helpTip(HelpText.mini)
                }
            }
            chordControls.padding(.top, Theme.S.m)
            Crossfade(shownKey ?? "", alignment: .top) { _ in
                if diatonic.isEmpty {
                    Text("Click a key on the wheel, or listen to a song").font(Theme.T.caption).foregroundColor(palette.a3)
                        .frame(maxWidth: .infinity, minHeight: ChordFace.height * 2 + 28)
                } else {
                    ChordGrid(diatonic: diatonic, borrowed: borrowed) { c, tonic in
                        ChordCell(chord: c, tonic: tonic, key: shownKey, actions: actions)
                    }
                    .padding(.top, Theme.S.m)
                }
            }
            .background(Group { if !Pocket.snapshot { MouseTracker(onMove: pointer) } })
            .onChange(of: key, perform: readingChanged)
        }
    }

    private var chordControls: some View {
        HStack(spacing: 0) { chordChoices }
    }

    @ViewBuilder private var chordChoices: some View {
            SegmentedChips(options: ChordQuality.allCases.map { .init(value: $0, title: $0.label, spoken: "Chords as \($0.spoken)") },
                           selected: prefs.quality,
                           onSelect: { q in var p = prefs; p.quality = q; actions.setHarmony(p) })
                .helpTip(HelpText.quality)
            Spacer(minLength: Theme.S.xs)
            SegmentedChips(options: Voicing.allCases.map { .init(value: $0, title: $0.label, spoken: "Voicing: \($0.spoken)") },
                           selected: prefs.voicing,
                           onSelect: { v in var p = prefs; p.voicing = v; actions.setHarmony(p) })
                .helpTip(HelpText.voicing)
    }
}

struct LCDRule: View {
    @Environment(\.palette) private var palette
    var body: some View { Rectangle().fill(palette.a4).frame(height: 1) }
}

struct ChordGrid<Cell: View>: View {
    @Environment(\.palette) private var palette
    let diatonic: [Chord]
    let borrowed: [Chord?]
    var gap: CGFloat = Theme.S.xs
    var cellHeight: CGFloat = ChordFace.height
    var rowTip = HelpText.chords
    var borrowedTip = HelpText.borrowed
    let cell: (Chord, Bool) -> Cell

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: gap) {
                ForEach(Array(diatonic.enumerated()), id: \.offset) { i, c in cell(c, i == 0) }
            }
            .helpTip(rowTip)
            if borrowed.contains(where: { $0 != nil }) {
                Text("BORROWED").captionStyle().foregroundColor(palette.a3)
                    .padding(.top, Theme.S.s).padding(.bottom, Theme.S.xs)
                    .accessibility(hidden: true)
                HStack(spacing: gap) {
                    ForEach(0..<7, id: \.self) { i in
                        if i < borrowed.count, let c = borrowed[i] {
                            cell(c, false)
                        } else {
                            Color.clear.frame(maxWidth: .infinity).frame(height: cellHeight)
                                .accessibility(hidden: true)
                        }
                    }
                }
                .helpTip(borrowedTip)
            }
        }
    }
}

struct ChordFace: View {
    @Environment(\.palette) private var palette
    let chord: Chord
    let tonic: Bool
    let lit: Bool
    var hint: String? = nil
    var height: CGFloat = ChordFace.height
    var hover = false
    var copied = false

    static let height: CGFloat = 48

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.R.cap, style: .continuous)
        let b = chord.borrowed
        let fill: Color = lit ? palette.a1 : hover ? palette.a4 : b ? .clear : tonic ? palette.a4 : palette.a5
        return VStack(spacing: 2) {
            Text(chord.name).font(Theme.T.value)
                .foregroundColor(lit ? palette.ink : tonic ? palette.a1 : palette.a2)
                .lineLimit(1).minimumScaleFactor(0.6)
            Text(copied ? "COPIED" : chord.roman).font(Theme.T.caption)
                .foregroundColor(lit ? palette.ink.opacity(0.8) : palette.a3)
                .lineLimit(1)
        }
        .padding(.horizontal, 3)
        .padding(.top, hint == nil ? 0 : Theme.S.s)
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .background(shape.fill(fill))
        .overlay(shape.stroke(lit ? Color.clear : tonic ? palette.a3 : palette.a4, lineWidth: 1))
        .overlay(mark, alignment: .topTrailing)
        .overlay(hintLabel, alignment: .topLeading)
    }

    @ViewBuilder private var mark: some View {
        if chord.borrowed {
            Circle().fill(lit ? palette.ink.opacity(0.7) : palette.a3).frame(width: 4, height: 4)
                .padding(Theme.S.xs).accessibility(hidden: true)
        }
    }

    @ViewBuilder private var hintLabel: some View {
        if let h = hint {
            Text(h).font(Theme.T.caption).foregroundColor(lit ? palette.ink.opacity(0.7) : palette.a3)
                .padding(.leading, Theme.S.xs).padding(.top, 2).accessibility(hidden: true)
        }
    }
}

struct ChordCell: View {
    let chord: Chord
    let tonic: Bool
    let key: String?
    let actions: PocketActions
    @State private var flash = false
    @State private var hover = false
    @State private var copied = false
    @State private var copiedToken = 0

    var body: some View {
        ChordFace(chord: chord, tonic: tonic, lit: flash, hover: hover, copied: copied)
        .contentShape(RoundedRectangle(cornerRadius: Theme.R.cap, style: .continuous))
        .onHover { h in withAnimation(Theme.Motion.hover) { hover = h } }
        .onTapGesture(perform: play)
        .onDrag(drag)
        .pointingHand()
        .nativeHelp(HelpText.chordTip(chord.name))
        .accessibilityElement(children: .ignore)
        .accessibility(label: Text("\(chord.name), \(chord.roman)\(chord.borrowed ? ", borrowed" : "")"))
        .accessibility(hint: Text(HelpText.chordHint()))
        .accessibility(addTraits: .isButton)
        .accessibilityAction(.default, play)
    }

    private func play() {
        actions.playChord(chord)
        withAnimation(Theme.Motion.press) { flash = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + Theme.Motion.pressHold) {
            withAnimation(Theme.Motion.fade) { flash = false }
        }
        if let copy = actions.copyChord {
            if copy(chord, key) { showCopied() } else { NSSound.beep() }
        }
    }

    private func showCopied() {
        copiedToken += 1
        let token = copiedToken
        withAnimation(Theme.Motion.press) { copied = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + Theme.Motion.noteHold) {
            guard token == copiedToken else { return }
            withAnimation(Theme.Motion.fade) { copied = false }
        }
    }

    private func drag() -> NSItemProvider {
        guard let url = ChordCell.dragFile(chord, key: key, actions: actions) else { NSSound.beep(); return NSItemProvider() }
        let p = NSItemProvider(object: url as NSURL)
        p.suggestedName = url.lastPathComponent
        return p
    }

    static func dragFile(_ chord: Chord, key: String?, actions: PocketActions) -> URL? { actions.chordFile(chord, key) }
}

struct MatchToRow: View {
    @Environment(\.palette) private var palette
    let key: String?
    let target: String?
    let pick: () -> Void
    let set: (String) -> Void

    private var shift: Int? {
        guard let k = key, let t = target else { return nil }
        return Transpose.shift(from: k, to: t)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.S.s) {
            HStack(spacing: Theme.S.s) {
                Text.cap("MATCH TO", palette).helpTip(HelpText.matchTo)
                ChipMenuButton(title: target ?? "PICK KEY", tracked: target == nil, action: pick)
                    .accessibility(label: Text(target.map { "Project key \($0). Change it" } ?? "Pick your project's key"))
                    .helpTip(HelpText.matchTo)
                Spacer(minLength: Theme.S.xs)
                if let l = MatchToRow.line(target: target, shift: shift) {
                    Crossfade(l, alignment: .trailing) { l in
                        Text(l).font(Theme.T.value).foregroundColor(palette.a1)
                            .lineLimit(1).minimumScaleFactor(0.85)
                    }
                    .helpTip(HelpText.pitchToFit)
                }
            }
            .frame(height: Theme.H.sm)
            SegmentedChips(options: Transpose.range.map { .init(value: $0, title: Transpose.label($0), spoken: Transpose.label($0)) },
                           selected: nil, enabled: key != nil, width: .fill, marked: 0,
                           onSelect: { n in if let k = key, let t = Transpose.target(from: k, by: n) { set(t) } },
                           lit: Set(Transpose.range.filter { Transpose.lit($0, shift: shift) }))
                .animation(Theme.Motion.swap, value: shift)
                .accessibilityElement(children: .ignore)
                .accessibility(label: Text(spoken))
                .helpTip(HelpText.matchShift)
        }
    }

    static func line(target: String?, shift: Int?) -> String? {
        guard let t = target, let s = shift else { return nil }
        return s == 0 ? "Already fits \(t)" : "Pitch the beat \(Transpose.label(s)) to fit \(t)"
    }

    private var spoken: String {
        guard let t = target else { return "Match to: no project key picked" }
        guard let s = shift else { return "Match to \(t): no key yet" }
        if s == 0 { return "Already fits \(t)" }
        return "Pitch the beat \(s > 0 ? "up" : "down") \(abs(s)) semitone\(abs(s) == 1 ? "" : "s") to fit \(t)"
    }
}

struct KeyWheel: View {
    @Environment(\.palette) private var palette
    let keys: [(String, Int)]
    var manual: ManualKey? = nil
    var onChoose: ((String) -> Void)? = nil
    var onClear: (() -> Void)? = nil

    static let side: CGFloat = 190
    static let innerRadius: CGFloat = 32
    static let middleRadius: CGFloat = 65
    static let outerRadius: CGFloat = 93

    static func slot(_ i: Int, minor: Bool) -> (pc: Int, minor: Bool) {
        let major = (i * 7) % 12
        return (minor ? (major + 9) % 12 : major, minor)
    }

    private var inUse: String? { ManualKey.inUse(keys: keys, pin: manual)?.name }

    func rank(_ pc: Int, minor: Bool) -> Int? {
        if let c = inUse.flatMap(KeyNames.parse), c.pitchClass == pc, c.minor == minor { return 0 }
        for k in keys.prefix(3) {
            if let c = KeyNames.parse(k.0), c.pitchClass == pc, c.minor == minor { return 1 }
        }
        return nil
    }

    var fits: Set<WheelKey> { inUse.map { KeyFit.keys($0) } ?? [] }

    @State private var hovered: Int?
    @Environment(\.manualHoverForced) private var forcedHover

    var manualSection: Int? {
        guard let m = manual, let i = (0..<12).first(where: { KeyWheel.slot($0, minor: m.minor).pc == m.pitchClass })
        else { return nil }
        return i * 2 + (m.minor ? 1 : 0)
    }

    func click(_ id: Int) {
        guard (0..<24).contains(id) else {
            AppLog.log("ERROR manual key selection: key wheel section \(id) does not resolve to a key; unchanged")
            return
        }
        if id == manualSection, let clear = onClear { clear(); return }
        let s = KeyWheel.slot(id / 2, minor: id % 2 == 1)
        onChoose?(name(s.pc, minor: s.minor))
    }

    var body: some View {
        let fit = fits
        let hover = forcedHover == "wheel" ? manualSection : hovered
        ZStack {
            ForEach(0..<12, id: \.self) { i in
                ForEach([false, true], id: \.self) { minor in
                    let s = KeyWheel.slot(i, minor: minor)
                    KeyWheelSection(index: i, minor: minor, name: name(s.pc, minor: minor),
                                    rank: rank(s.pc, minor: minor),
                                    fit: fit.contains(WheelKey(s.pc, minor: minor)),
                                    manual: manual?.isKey(s.pc, minor: minor) ?? false,
                                    hover: hover == i * 2 + (minor ? 1 : 0),
                                    onChoose: onChoose.map { _ in { _ in click(i * 2 + (minor ? 1 : 0)) } },
                                    onClear: onClear.map { _ in { click(i * 2 + (minor ? 1 : 0)) } })
                }
            }
            KeyWheelGrid().allowsHitTesting(false)
            center
            if !Pocket.snapshot {
                MouseTracker { p in
                    let id = p.flatMap(KeyWheel.section(at:))
                    if id != hovered { hovered = id }
                }
            }
        }
        .frame(width: KeyWheel.side, height: KeyWheel.side)
        .hoverCard(hover.map(tip(for:)), width: 196, follow: true)
        .accessibilityElement(children: .contain)
        .accessibility(label: Text("Key wheel"))
    }

    func tip(for id: Int) -> HelpTip {
        let i = id / 2, minor = id % 2 == 1
        let s = KeyWheel.slot(i, minor: minor)
        let info = info(s.pc, minor: minor)
        return HelpTip(title: info.title, body: info.why)
    }

    static func section(at p: CGPoint) -> Int? {
        let dx = Double(p.x - side / 2), dy = Double(p.y - side / 2)
        let r = CGFloat((dx * dx + dy * dy).squareRoot())
        guard r >= innerRadius, r <= outerRadius else { return nil }
        var a = atan2(dx, -dy) * 180 / .pi
        if a < 0 { a += 360 }
        let i = Int((a + 15) / 30) % 12
        return i * 2 + (r < middleRadius ? 1 : 0)
    }

    func name(_ pc: Int, minor: Bool) -> String {
        KeyWheel.name(pc, minor: minor, keys: keys)
    }

    static func name(_ pc: Int, minor: Bool, keys: [(String, Int)]) -> String {
        for k in keys {
            guard let c = KeyNames.parse(k.0) else { logUnresolved(k.0); continue }
            if c.pitchClass == pc && c.minor == minor { return k.0.trimmingCharacters(in: .whitespaces) }
        }
        return KeyChoice.keyName(pc, minor: minor)
    }

    private static var unresolvedLogged = Set<String>()
    private static let unresolvedLock = NSLock()

    private static func logUnresolved(_ name: String) {
        unresolvedLock.lock(); defer { unresolvedLock.unlock() }
        guard unresolvedLogged.insert(name).inserted else { return }
        AppLog.log("ERROR key wheel spelling: reading key \"\(name)\" does not resolve to a key; the wheel keeps its own spelling")
    }

    static func notes(_ pc: Int, minor: Bool) -> Set<Int> {
        Set((minor ? Scale.naturalMinor : Scale.major).map { ($0 + pc) % 12 })
    }

    func percent(_ pc: Int, minor: Bool) -> Int? {
        if let m = manual, m.isKey(pc, minor: minor) { return m.detected }
        for k in keys.prefix(3) {
            if let c = KeyNames.parse(k.0), c.pitchClass == pc, c.minor == minor { return k.1 }
        }
        return nil
    }

    func info(_ pc: Int, minor: Bool) -> (title: String, why: String) {
        let name = self.name(pc, minor: minor)
        let title = percent(pc, minor: minor).map { "\(name) · \($0)% SURE" } ?? name
        if let m = manual, m.isKey(pc, minor: minor) {
            return (title, "\(HelpText.manualLocked) \(HelpText.manualWheelReset)")
        }
        guard let k = inUse, let t = KeyNames.parse(k) else {
            return (title, "Click to use it as the key.")
        }
        if t.pitchClass == pc && t.minor == minor {
            return (title, "Beat Key's pick: the closest match to what it heard.")
        }
        let topName = self.name(t.pitchClass, minor: t.minor)
        let shared = KeyWheel.notes(pc, minor: minor).intersection(KeyWheel.notes(t.pitchClass, minor: t.minor)).count
        let mode = minor ? "minor" : "major"
        if shared == 7 {
            return (title, "The relative \(mode) of \(topName): the same seven notes, so the two are easy to mix up.")
        }
        if shared == 6 {
            return (title, "Next to \(topName) on the circle of fifths. They differ by one note, so they fit together.")
        }
        if pc == t.pitchClass {
            return (title, "Same root as \(topName), but \(mode). Three notes differ.")
        }
        return (title, "Shares \(shared) of 7 notes with \(topName)" + (shared <= 4 ? ", so it clashes." : "."))
    }

    private var center: some View {
        ZStack {
            if let k = inUse, let code = Camelot.code(k) {
                Crossfade(code) { code in
                    Text(code).font(Theme.T.value).foregroundColor(palette.a2)
                }
            }
        }
        .frame(width: KeyWheel.innerRadius * 2, height: KeyWheel.innerRadius * 2)
        .contentShape(Circle())
        .helpTip(HelpText.camelot)
        .accessibility(hidden: true)
    }
}

struct RingSector: Shape {
    let index: Int
    let inner: CGFloat
    let outer: CGFloat
    var inset: CGFloat = 0

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let mid = Double(index) * 30 - 90
        let r0 = inner + inset, r1 = outer - inset
        let d0 = Double(inset / r0) * 180 / .pi, d1 = Double(inset / r1) * 180 / .pi
        var p = Path()
        p.addArc(center: c, radius: r1, startAngle: .degrees(mid - 15 + d1), endAngle: .degrees(mid + 15 - d1), clockwise: false)
        p.addArc(center: c, radius: r0, startAngle: .degrees(mid + 15 - d0), endAngle: .degrees(mid - 15 + d0), clockwise: true)
        p.closeSubpath()
        return p
    }
}

private struct KeyWheelGrid: View {
    @Environment(\.palette) private var palette
    var body: some View {
        Canvas { ctx, size in
            let c = CGPoint(x: size.width / 2, y: size.height / 2)
            let r0 = KeyWheel.innerRadius, r1 = KeyWheel.middleRadius, r2 = KeyWheel.outerRadius
            var circles = Path()
            for r in [r0, r1, r2] { circles.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)) }
            var lines = Path()
            for i in 0..<12 {
                let a = (Double(i) * 30 - 90 + 15) * .pi / 180
                lines.move(to: CGPoint(x: c.x + CGFloat(cos(a)) * r0, y: c.y + CGFloat(sin(a)) * r0))
                lines.addLine(to: CGPoint(x: c.x + CGFloat(cos(a)) * r2, y: c.y + CGFloat(sin(a)) * r2))
            }
            ctx.stroke(circles, with: .color(palette.a4), lineWidth: 1)
            ctx.stroke(lines, with: .color(palette.a4), lineWidth: 1)
        }
        .frame(width: KeyWheel.side, height: KeyWheel.side)
    }
}

private struct KeyWheelSection: View {
    @Environment(\.palette) private var palette
    let index: Int
    let minor: Bool
    let name: String
    let rank: Int?
    let fit: Bool
    var manual = false
    let hover: Bool
    let onChoose: ((String) -> Void)?
    var onClear: (() -> Void)? = nil

    var body: some View {
        let inner = minor ? KeyWheel.innerRadius : KeyWheel.middleRadius
        let outer = minor ? KeyWheel.middleRadius : KeyWheel.outerRadius
        let shape = RingSector(index: index, inner: inner, outer: outer)
        let fill: Color = manual ? palette.manualWhite
            : rank == 0 ? palette.a1 : (rank == 1 || (hover && onChoose != nil)) ? palette.a4 : .clear
        let mid = Double(index) * .pi / 6, r = (inner + outer) / 2
        let ink: Color = manual ? ManualLook.ink
            : rank == 0 ? palette.ink : (rank == 1 || hover) ? palette.a1 : fit ? palette.a2 : palette.a3
        let resetting = manual && hover && onClear != nil
        let label = ZStack {
            Text(name).font(Theme.face(minor ? Theme.T.captionSize : Theme.T.valueSize))
                .lineLimit(1).minimumScaleFactor(0.8)
                .opacity(resetting ? 0 : 1)
            Image(systemName: ManualLook.resetSymbol)
                .font(.system(size: minor ? 10 : 13, weight: .bold))
                .opacity(resetting ? 1 : 0)
        }
            .foregroundColor(ink)
            .frame(width: minor ? 30 : 36)
            .offset(x: CGFloat(sin(mid)) * r, y: -CGFloat(cos(mid)) * r)
            .animation(Theme.Motion.hover, value: resetting)
        let body = ZStack {
            shape.fill(fill)
                .paletteGlow(HouseGlow.Full.litButton, palette, active: manual || rank == 0,
                             color: manual ? palette.manualWhite : nil)
            if fit && rank == nil {
                RingSector(index: index, inner: inner, outer: outer, inset: 2.5)
                    .stroke(palette.a3, lineWidth: 1)
            }
            label
        }
        .frame(width: KeyWheel.side, height: KeyWheel.side)
        .contentShape(shape)
        .animation(Theme.Motion.swap, value: rank)
        .animation(Theme.Motion.swap, value: manual)
        .animation(Theme.Motion.swap, value: fit)
        .animation(Theme.Motion.hover, value: hover)
        let spoken = "\(minor ? String(name.dropLast()) : name) \(minor ? "minor" : "major")"
        let role = manual ? ", the key, selected manually" : rank == 0 ? ", the key" : rank == 1 ? ", a runner-up" : fit ? ", fits the key" : ""
        return Group {
            if manual, let clear = onClear {
                Button(action: clear) { body }
                    .buttonStyle(KeyWheelPress())
                    .pointingHand()
                    .accessibility(label: Text(spoken + role))
                    .accessibility(hint: Text("Resets the manual selection: Beat Key detects the key again"))
                    .accessibility(addTraits: .isSelected)
            } else if let choose = onChoose {
                Button(action: { choose(name) }) { body }
                    .buttonStyle(KeyWheelPress())
                    .pointingHand()
                    .accessibility(label: Text(spoken + role))
                    .accessibility(hint: Text("Makes it the key"))
                    .accessibility(addTraits: rank == 0 ? .isSelected : [])
            } else {
                body.accessibility(label: Text(spoken))
            }
        }
    }
}

private struct KeyWheelPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.brightness(configuration.isPressed ? 0.12 : 0)
    }
}

struct NotesHeard: View {
    @Environment(\.palette) private var palette
    let chroma: [Double]
    let scale: Scale?

    static func levels(_ chroma: [Double]) -> [Double] {
        let m = chroma.map { max(0, $0) }.max() ?? 0
        return chroma.map { m > 0 ? max(0, $0) / m : 0 }
    }

    var body: some View {
        let lv = NotesHeard.levels(chroma)
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<12, id: \.self) { pc in
                let inScale = scale?.notes.contains(pc) ?? false
                let tonic = scale?.tonic == pc
                VStack(spacing: Theme.S.xs) {
                    GeometryReader { g in
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 1.5).fill(palette.a5)
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(tonic ? palette.a1 : inScale ? palette.a2 : palette.a4)
                                .frame(height: max(2, g.size.height * CGFloat(lv[pc])))
                                .animation(Theme.Motion.value, value: lv[pc])
                        }
                    }
                    .padding(.horizontal, 1)
                    Crossfade(scale?.name(pc) ?? KeyNames.pitchName(pc, sharps: true)) { n in
                        Text(n).font(Font.custom("HelveticaNeue-Bold", size: 8)).fixedSize()
                            .foregroundColor(inScale ? palette.a2 : palette.a3)
                    }
                    .frame(height: 12)
                    Circle().fill(inScale ? palette.a2 : .clear).frame(width: 3, height: 3)
                }
                .frame(maxWidth: .infinity)
            }
        }
        .animation(Theme.Motion.swap, value: scale)
        .accessibilityElement(children: .ignore)
        .accessibility(label: Text(spoken(lv)))
    }

    private func spoken(_ lv: [Double]) -> String {
        let order = (0..<12).filter { lv[$0] > 0.05 }.sorted { lv[$0] > lv[$1] }.prefix(7)
        let names = order.map { scale?.name($0) ?? KeyNames.pitchName($0, sharps: true) }
        return names.isEmpty ? "Notes heard: none" : "Notes heard, strongest first: " + names.joined(separator: ", ")
    }
}

struct MouseTracker: NSViewRepresentable {
    let onMove: (CGPoint?) -> Void

    func makeNSView(context: Context) -> TrackView {
        let v = TrackView()
        v.onMove = onMove
        return v
    }

    func updateNSView(_ v: TrackView, context: Context) { v.onMove = onMove }

    final class TrackView: NSView {
        var onMove: ((CGPoint?) -> Void)?
        override var isFlipped: Bool { true }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero,
                                           options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                           owner: self, userInfo: nil))
        }

        override func mouseEntered(with e: NSEvent) { onMove?(convert(e.locationInWindow, from: nil)) }
        override func mouseMoved(with e: NSEvent) { onMove?(convert(e.locationInWindow, from: nil)) }
        override func mouseExited(with e: NSEvent) { onMove?(nil) }
    }
}
