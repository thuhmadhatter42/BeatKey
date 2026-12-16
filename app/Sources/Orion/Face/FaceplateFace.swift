import AppKit
import SwiftUI

struct FaceplateFace: View {
    let state: PocketState
    let picked: [URL]
    @Binding var url: String
    @Binding var fieldFocused: Bool
    @Binding var pickFocused: Bool
    var actions = PocketActions()
    var files = FileActions()

    struct FileActions {
        var openAudio: () -> Void = {}
        var find: () -> Void = {}
    }

    enum Cap: Hashable {
        case analyzeFile, importAudio, analyzeSelection, exportMidi, autoTune, daw, session
    }

    static let padding: CGFloat = Theme.S.l
    static let gap: CGFloat = Theme.S.s
    static let ruleHeight: CGFloat = 32
    static let listenWidth: CGFloat = 112
    static let capWidth: CGFloat = 138
    static let moreTrailing: CGFloat = 20

    static func frontWidth(_ surface: FaceSurface) -> CGFloat { surface == .app ? 464 : 376 }
    static func moreWidth(_ surface: FaceSurface) -> CGFloat {
        (surface == .app ? 400 : HarmonyPanel.width) + moreTrailing
    }
    static func keyboardHeight(_ surface: FaceSurface) -> CGFloat { surface == .app ? 76 : 64 }
    static func topInset(_ surface: FaceSurface) -> CGFloat {
        surface == .app ? FaceHeader.railInset + FaceHeader.railHeight + 14 : padding + FaceHeader.height + 15
    }
    static func caps(_ surface: FaceSurface, canAnalyzeSelection: Bool = false) -> [[Cap]] {
        switch surface {
        case .bar: return [[.analyzeFile, .exportMidi], [.autoTune, .daw]]
        case .app: return [[.exportMidi, .autoTune, .daw]]
        case .plugin:
            return [canAnalyzeSelection ? [.importAudio, .analyzeSelection] : [.importAudio], [.autoTune, .daw], [.session, .exportMidi]]
        case .suite: return [[.importAudio, .exportMidi], [.autoTune, .daw], [.session]]
        }
    }
    private static func stack(_ rows: Int) -> CGFloat { CGFloat(rows) * Theme.H.lg + CGFloat(max(0, rows - 1)) * gap }
    private static func inputRows(_ surface: FaceSurface) -> Int {
        1 + (surface.showsFileControls ? 1 : 0) + (surface.showsListen ? 1 : 0)
    }
    static func size(_ surface: FaceSurface, advanced: Bool) -> CGSize {
        let height = topInset(surface) + LCD.height(surface) + padding + stack(inputRows(surface))
            + ruleHeight + stack(caps(surface).count) + padding + FaceNav.height + padding
        return CGSize(width: frontWidth(surface) + (advanced ? moreWidth(surface) : 0), height: height)
    }
    static func pluginSize(advanced: Bool) -> CGSize { size(.plugin, advanced: advanced) }

    private var surface: FaceSurface { state.surface }

    var body: some View {
        let size = FaceplateFace.size(surface, advanced: state.advanced)
        HStack(alignment: .top, spacing: 0) {
            front.frame(width: FaceplateFace.frontWidth(surface))
                .overlay(colorWheel, alignment: .bottomTrailing)
                .zIndex(1)
            if state.advanced { more.frame(width: FaceplateFace.moreWidth(surface)) }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .overlay(rail, alignment: .top)
        .overlay(SideTab(open: state.advanced, action: actions.toggleAdvanced), alignment: .trailing)
        .background(plate)
        .environment(\.helpMode, state.help)
        .helpTipLayer()
        .background(Theme.hex(0x39393c).edgesIgnoringSafeArea(.all))
    }

    private var plate: some View {
        Theme.facePlate
            .overlay(Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1), alignment: .top)
            .overlay(Rectangle().fill(Theme.black).frame(height: 1).offset(y: -1), alignment: .top)
    }

    @ViewBuilder private var rail: some View {
        if surface == .app {
            FaceHeader(state: state, onHelp: actions.toggleHelp).padding(FaceHeader.railInset)
        }
    }

    var front: some View {
        VStack(spacing: 0) {
            if surface != .app {
                FaceHeader(state: state, onHelp: actions.toggleHelp).padding(.bottom, 15)
            }
            LCD(state: state, actions: actions)
            inputs.padding(.top, FaceplateFace.padding).zIndex(1)
            rule.frame(height: FaceplateFace.ruleHeight)
            caps
            FaceNav(items: nav).padding(.top, FaceplateFace.padding)
        }
        .padding(.horizontal, FaceplateFace.padding)
        .padding(.top, surface == .app ? FaceplateFace.topInset(.app) : FaceplateFace.padding)
        .padding(.bottom, FaceplateFace.padding)
    }

    private var more: some View {
        HarmonyPanel(state: state, actions: actions)
            .padding(.top, surface == .app ? FaceplateFace.topInset(.app) : FaceplateFace.padding)
            .padding(.bottom, FaceplateFace.padding)
            .padding(.trailing, FaceplateFace.moreTrailing)
    }

    private var inputs: some View {
        VStack(spacing: FaceplateFace.gap) {
            HStack(spacing: FaceplateFace.gap) {
                LinkField(text: $url, focused: $fieldFocused, onSubmit: { actions.downloadPressed(state) }) {
                    if surface.showsFormat { DownloadFormatChip(state: state, action: actions.pickFormat) }
                }
                DownloadCap(state: state, action: { actions.downloadPressed(state) }).frame(width: FaceplateFace.capWidth)
            }
            .overlay(downloadMenu, alignment: .bottomTrailing)
            .zIndex(1)
            if surface.showsFileControls { fileRow }
            if surface.showsListen {
                HStack(spacing: FaceplateFace.gap) {
                    ListenTransport(state: state, width: FaceplateFace.listenWidth, toggleListen: actions.toggleListen,
                                    toggleHold: actions.toggleHold, newSong: actions.newSong)
                    SourceField(source: state.source, level: state.level, listening: state.listening, action: actions.pickSource)
                }
            }
        }
    }

    @ViewBuilder private var downloadMenu: some View {
        if let m = state.downloadMenu {
            DownloadMenuPanel(menu: m, pick: actions.pickPlacement, dismiss: actions.closeDownloadMenu)
                .fixedSize()
                .helpOccluder()
                .offset(y: -(Theme.H.lg + Theme.S.xs))
        }
    }

    @ViewBuilder private var colorWheel: some View {
        if let c = state.wheelColor {
            ColorWheelPanel(picked: c, pick: actions.pickColor, dismiss: actions.color)
                .helpOccluder()
                .padding(.trailing, FaceplateFace.padding)
                .padding(.bottom, FaceplateFace.padding + FaceNav.height + FaceplateFace.gap)
        }
    }

    private var fileRow: some View {
        let ready = Faceplate.isFindLit(picked, busy: state.busy)
        return HStack(spacing: FaceplateFace.gap) {
            AudioPickField(label: Faceplate.pickLabel(picked), focused: $pickFocused,
                           onOpen: files.openAudio, onSubmit: { ready ? files.find() : files.openAudio() })
                .helpTip(HelpText.openAudio)
            Button(action: files.find) { SSLCapStyle.label("ANALYZE").lineLimit(1).frame(maxWidth: .infinity) }
                .buttonStyle(SSLCapStyle(ready: ready))
                .frame(width: FaceplateFace.capWidth)
                .accessibility(label: Text("Analyze"))
                .accessibility(hint: Text(ready ? "Finds the BPM and key of the chosen audio" : "Open an audio file first"))
                .helpTip(HelpText.findKey)
        }
    }

    @ViewBuilder private var rule: some View {
        if let s = state.status {
            StatusLine(status: s)
        } else {
            Rectangle().fill(Theme.black).frame(height: 1)
                .overlay(Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1).offset(y: 1))
        }
    }

    private var caps: some View {
        VStack(spacing: FaceplateFace.gap) {
            ForEach(FaceplateFace.caps(surface, canAnalyzeSelection: state.canAnalyzeSelection), id: \.self) { row in
                HStack(spacing: FaceplateFace.gap) {
                    ForEach(row, id: \.self) { cap($0).frame(maxWidth: .infinity) }
                }
            }
        }
    }

    @ViewBuilder private func cap(_ c: Cap) -> some View {
        switch c {
        case .analyzeFile:
            ActionCap(title: "ANALYZE FILE", ready: !state.busy, label: "Analyze a file", action: actions.analyzeFile)
                .helpTip(HelpText.findKey)
        case .importAudio:
            ActionCap(title: "IMPORT AUDIO", ready: !state.busy, label: "Import audio", action: actions.importAudio)
                .helpTip(HelpText.importAudio)
        case .analyzeSelection:
            ActionCap(title: "ANALYZE SELECTION", ready: !state.busy, label: "Analyze the selection", action: actions.analyzeSelection)
                .helpTip(HelpText.analyzeSelection)
        case .exportMidi:
            ExportMidiCap(state: state, action: actions.exportMidi, drag: actions.midiDrag)
        case .autoTune:
            AutoTuneCap(state: state, send: actions.sendAutoTune)
        case .daw:
            SendDAWCap(state: state, action: actions.sendDAW)
        case .session:
            HStack(spacing: FaceplateFace.gap) {
                SessionField(tempo: state.sessionTempo)
                NewSongCap(lit: state.listening || state.result != nil, keys: state.newSongKeys, action: actions.newSong)
            }
        }
    }

    private var nav: [FaceNav.Item] {
        var items = [FaceNav.Item(title: "RECENT", label: "Recent readings", tip: HelpText.recent,
                                  enabled: !state.recents.isEmpty, menu: true, action: actions.showRecents)]
        if surface == .bar {
            items.append(FaceNav.Item(title: "WINDOW", label: "Open the Beat Key window", tip: HelpText.openWindow, action: actions.openWindow))
        }
        if surface.showsSettings {
            items.append(FaceNav.Item(title: "SETTINGS", label: "Settings", tip: HelpText.settings, action: actions.settings))
        }
        items.append(FaceNav.Item(title: "COLOR", label: "Display colour", tip: HelpText.color, on: state.colorOpen, swatch: true,
                                  action: actions.color))
        if surface != .bar {
            items.append(FaceNav.Item(title: "REPORT", label: "Send a report", tip: HelpText.report, action: actions.report))
        }
        return items
    }
}

struct SideTab: View {
    @Environment(\.palette) private var palette
    let open: Bool
    let action: () -> Void
    @State private var hover = false

    static let label = "ADVANCED"
    static let size = CGSize(width: 13, height: 76)

    var body: some View {
        Button(action: action) {
            Trapezoid()
                .fill(LinearGradient(gradient: Gradient(colors: hover ? [Theme.hex(0x5a5853), Theme.hex(0x5a5853)]
                                                                      : [Theme.hex(0x4a4946), Theme.hex(0x343331)]),
                                     startPoint: .leading, endPoint: .trailing))
                .overlay(Image(systemName: open ? "chevron.left" : "chevron.right")
                    .font(.system(size: 9, weight: .bold)).foregroundColor(palette.a1))
                .frame(width: SideTab.size.width, height: SideTab.size.height)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { hover = $0 }
        .animation(Theme.Motion.hover, value: hover)
        .pointingHand()
        .nativeHelp("The key wheel, chords and MATCH TO")
        .helpTip(HelpText.advanced)
        .accessibility(label: Text(SideTab.label.capitalized))
        .accessibility(value: Text(open ? "open" : "closed"))
        .accessibility(hint: Text(open ? "Hides the key wheel, chords and Match To" : "Shows the key wheel, chords and Match To"))
    }
}

private struct Trapezoid: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.maxX, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.84))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + r.height * 0.16))
        p.closeSubpath()
        return p
    }
}
