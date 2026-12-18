import AppKit
import SwiftUI

enum Readout {
    case idle
    case working(stage: String, download: Bool)
    case result(Result, page: String?, download: Bool, note: String? = nil, options: ResultOptions = ResultOptions())
    case error(String, download: Bool, hint: String? = nil)
    case doctor(DoctorReport)
    case login(String, String, caption: String?)
    case listening(status: String)
}

struct ResultOptions {
    var factor: TempoFactor = .one
    var tuning: TuningMeter? = nil
    var onCycleTempo: (() -> Void)? = nil
    var live: (lamp: Lamp, status: String, source: String)? = nil
}

struct LCD: View {
    @Environment(\.palette) private var palette
    let state: PocketState
    var actions = PocketActions()

    static let padding: CGFloat = Theme.S.l
    static func height(_ surface: FaceSurface) -> CGFloat {
        padding * 2 + Dial.side + Theme.S.s + KeyStrip.height(keyboard: FaceplateFace.keyboardHeight(surface))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            top.frame(height: Dial.side)
            KeyStrip(state: state, onManual: actions.manualMenu,
                     keyboardHeight: FaceplateFace.keyboardHeight(state.surface), actions: actions)
                .padding(.top, Theme.S.s)
        }
        .padding(LCD.padding)
        .frame(height: LCD.height(state.surface), alignment: .top)
        .lcdGlass(radius: Theme.R.well)
        .background(state.dropTargeted ? AnyView(dropRing) : AnyView(LCD.lip(radius: Theme.R.well)))
    }

    static func lip(radius r: CGFloat) -> some View {
        RoundedRectangle(cornerRadius: r, style: .continuous).fill(Color.white.opacity(0.06)).offset(y: 1).padding(-1)
    }

    private var dropRing: some View {
        let ring = RoundedRectangle(cornerRadius: Theme.R.well + 2, style: .continuous)
        return ZStack {
            ring.fill(palette.amber(0.35)).padding(-2).blur(radius: 11)
            ring.fill(palette.amber).padding(-2)
        }
    }

    @ViewBuilder private var top: some View {
        if state.dropTargeted {
            DropReadout()
        } else {
            HStack(alignment: .top, spacing: Theme.S.l) {
                Dial(state: state, actions: actions).frame(width: Dial.side, height: Dial.side)
                right.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }

    @ViewBuilder private var right: some View {
        switch state.readout {
        case .result(let r, let page, _, let note, let o):
            ResultSide(result: r, page: page, note: note, options: o, state: state, actions: actions)
        case .working(let stage, let download):
            progress(Faceplate.stageText(stage)) { steps(stage, download) }
                .accessibility(label: Text(Faceplate.stageText(stage).capitalized))
        case .listening(let status):
            progress("LISTENING") {
                Text(status).captionStyle().foregroundColor(palette.a2)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .accessibility(label: Text("Listening. \(status.lowercased())"))
        case .error(let m, let download, let hint):
            message(Faceplate.errorText(m), hint ?? Faceplate.failureHint(download: download), red: true)
        case .login(let a, let b, _):
            message(a, b)
        case .doctor(let r):
            message(r.title, r.line, red: r.outcome == .failed).helpTip(HelpText.doctorResult)
        case .idle:
            VStack(alignment: .leading, spacing: Theme.S.s) {
                Text(Faceplate.idleTitle).font(Theme.T.title).foregroundColor(palette.a2)
                Text(Faceplate.idleHint).font(Theme.T.caption)
                    .foregroundColor(palette.a3).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .ignore)
            .accessibility(label: Text(Faceplate.idleLabel))
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .helpTip(state.surface == .bar ? HelpText.dropZone : HelpText.readout)
        }
    }

    private func progress<V: View>(_ title: String, @ViewBuilder _ detail: () -> V) -> some View {
        VStack(alignment: .leading, spacing: Theme.S.m) {
            Text(title).font(Theme.T.title).tracking(Theme.T.titleTracking)
                .foregroundColor(palette.a1).lineLimit(2).minimumScaleFactor(0.8)
                .fixedSize(horizontal: false, vertical: true)
            RunningBar()
            detail()
        }
        .accessibilityElement(children: .ignore)
    }

    @ViewBuilder private func steps(_ stage: String, _ download: Bool) -> some View {
        let lights = Faceplate.stepLights(stage: stage, download: download)
        if Faceplate.isDoctorStage(stage) {
            let at = lights.firstIndex { $0.1 == .on } ?? 0
            Text("STEP \(at + 1) OF \(lights.count)").captionStyle().foregroundColor(palette.a2)
        } else {
            HStack(spacing: Theme.S.s) {
                ForEach(lights, id: \.0) { name, step in
                    Text(step == .done ? "✓ \(name)" : name).captionStyle()
                        .lineLimit(1).fixedSize()
                        .foregroundColor(step == .on ? palette.a1 : step == .done ? palette.a2 : palette.a3)
                }
            }
        }
    }

    private func message(_ a: String, _ b: String, red: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: Theme.S.s) {
            Text(a).font(Theme.T.value).foregroundColor(red ? Theme.redText : palette.a1)
                .lineLimit(4).minimumScaleFactor(0.8)
            Text(b).captionStyle().foregroundColor(red ? Theme.redHint(highContrast: palette.highContrast) : palette.a2)
                .lineLimit(3).minimumScaleFactor(0.8)
        }
        .accessibilityElement(children: .ignore)
        .accessibility(label: Text("\(a.capitalized). \(b.lowercased())"))
    }
}

struct ResultSide: View {
    @Environment(\.palette) private var palette
    let result: Result
    let page: String?
    let note: String?
    let options: ResultOptions
    let state: PocketState
    let actions: PocketActions

    var body: some View {
        let bpm = Tempo.text(result, factor: options.factor)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: Theme.S.s) {
                Text.cap("BPM", palette).helpBlocker()
                if state.surface == .app, let period = Faceplate.tempoPeriod(bpm) { TempoLight(period: period).helpBlocker() }
                Spacer(minLength: Theme.S.xs)
                FactorChips(factor: options.factor, enabled: bpm != nil, set: actions.setFactor)
            }
            .frame(height: Theme.H.sm)
            Button(action: { options.onCycleTempo?() }) {
                BPMNumber(text: bpm, whole: Theme.T.keySize, fraction: Theme.T.titleSize, reserveFraction: options.live != nil)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlainButtonStyle())
            .pointingHand()
            .frame(height: 40)
            .padding(.top, Theme.S.xs)
            .accessibility(label: Text(bpmLabel(bpm)))
            .accessibility(hint: Text("Click to switch between normal, double and half time"))
            .helpTip(HelpText.bpm)
            Spacer(minLength: 0)
            file
        }
        .padding(.vertical, Theme.S.xs)
    }

    @ViewBuilder private var file: some View {
        if state.surface == .app, options.live == nil {
            if page != nil {
                VStack(alignment: .leading, spacing: Theme.S.xs) {
                    name
                    HStack(spacing: Theme.S.m) { pager; Spacer(minLength: 0); FinderLink(file: result.file) }
                }
            } else {
                HStack(spacing: Theme.S.s) { name; Spacer(minLength: 0); FinderLink(file: result.file) }
            }
        } else {
            name
        }
    }

    private var shownName: String { options.live == nil ? result.name : state.source }

    private var name: some View {
        Text(note ?? shownName)
            .font(note == nil ? Theme.T.body : Theme.T.caption)
            .foregroundColor(note == nil ? Theme.textHi : palette.a2)
            .lineLimit(1).truncationMode(.middle)
            .frame(height: Theme.H.xs)
            .accessibility(label: Text(note ?? shownName))
            .helpTip(HelpText.fileLine)
    }

    @ViewBuilder private var pager: some View {
        if let p = page {
            HStack(spacing: Theme.S.xs) {
                PageArrow(glyph: "‹", label: "Previous file") { actions.page(-1) }
                Text(p).captionStyle().foregroundColor(palette.a2).accessibility(label: Text(p.lowercased())).helpBlocker()
                PageArrow(glyph: "›", label: "Next file") { actions.page(1) }
            }
            .frame(height: Theme.H.xs)
        }
    }

    private func bpmLabel(_ bpm: String?) -> String {
        guard let b = bpm else { return "BPM not found" }
        return "BPM \(b)" + (options.factor == .double ? ", double time" : options.factor == .half ? ", half time" : "")
    }
}

extension View {
    func lcdGlass(radius r: CGFloat) -> some View { modifier(LCDGlass(r: r)) }
}

private struct LCDGlass: ViewModifier {
    @Environment(\.palette) private var palette
    let r: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: r, style: .continuous)
        return content.overlay(Theme.vertical([(Color.white.opacity(palette.highContrast ? 0 : 0.07), 0), (Color.white.opacity(0), 0.45)])
            .allowsHitTesting(false))
        .background(palette.highContrast ? Theme.vertical([(Theme.black, 0), (Theme.black, 1)])
                                       : Theme.vertical([(Theme.hex(0x0a0c09), 0), (Theme.hex(0x050604), 1)]))
        .clipShape(shape)
        .innerShadow(shape, Color.black.opacity(0.95), blur: 6, y: 2)
        .innerShadow(shape, Color.white.opacity(0.03), blur: 0, y: -1)
        .ring(radius: r, spread: 1, Theme.black)
    }
}

struct DropReadout: View {
    @Environment(\.palette) private var palette
    var body: some View {
        VStack(spacing: Theme.S.s) {
            Text("DROP TO GET BPM AND KEY").font(Theme.T.title).tracking(Theme.T.titleTracking)
                .foregroundColor(palette.a1).lineLimit(1).minimumScaleFactor(0.7)
            Text("The file stays where it is").font(Theme.T.caption).foregroundColor(palette.a2)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct RunningBar: View {
    @Environment(\.palette) private var palette
    static let sweepAnimation = Animation.timingCurve(0.4, 0, 0.2, 1, duration: 1.4).repeatForever(autoreverses: false)
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var sweep = false

    var body: some View {
        GeometryReader { g in
            let w = g.size.width * 0.4
            ZStack(alignment: .leading) {
                palette.a4
                palette.a1.frame(width: w)
                    .offset(x: reduceMotion ? 0 : (sweep ? w * 2.6 : -w))
                    .animation(sweep ? RunningBar.sweepAnimation : nil, value: sweep)
            }
        }
        .frame(height: 3)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .onAppear {
            guard !reduceMotion else { return }
            DispatchQueue.main.async { sweep = true }
        }
        .onDisappear { sweep = false }
    }
}

private struct FinderLink: View {
    @Environment(\.palette) private var palette
    let file: URL
    @State private var hover = false

    var body: some View {
        Button(action: {
            AppLog.log("window: show in finder")
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }) {
            Text("SHOW IN FINDER ›").captionStyle()
                .foregroundColor(hover ? palette.a1 : palette.a2)
                .fixedSize()
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { hover = $0 }
        .animation(Theme.Motion.hover, value: hover)
        .pointingHand()
        .accessibility(label: Text("Show in Finder"))
        .helpTip(HelpText.showInFinder)
    }
}

extension View {
    func pointingHand() -> some View {
        onHover { inside in if inside { NSCursor.pointingHand.push() } else { NSCursor.pop() } }
    }
}

struct TempoLight: View {
    @Environment(\.palette) private var palette
    let period: TimeInterval
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var active
    @State private var lit = true
    @State private var timer: Timer?

    var body: some View {
        Circle().fill(palette.amber)
            .frame(width: 7, height: 7)
            .paletteGlow(HouseGlow.Full.led, palette)
            .opacity(lit ? 1 : 0.15)
            .onAppear(perform: restart)
            .onDisappear(perform: stop)
            .onChange(of: reduceMotion) { _ in restart() }
            .onChange(of: active) { _ in restart() }
            .onChange(of: period) { _ in restart() }
            .accessibility(hidden: true)
    }

    private var running: Bool { !reduceMotion && active == .key }

    private func restart() {
        stop()
        lit = true
        guard running else { return }
        let p = period
        let t = Timer(timeInterval: p, repeats: true) { _ in
            lit = true
            DispatchQueue.main.asyncAfter(deadline: .now() + p * 0.2) { if timer != nil { lit = false } }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        DispatchQueue.main.asyncAfter(deadline: .now() + p * 0.2) { if timer != nil { lit = false } }
    }

    private func stop() {
        timer?.invalidate()
        timer = nil
    }
}

