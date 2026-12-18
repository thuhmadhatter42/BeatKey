import SwiftUI

struct FaceHeader: View {
    let state: PocketState
    let onHelp: () -> Void

    static let railInset: CGFloat = 10
    static let railHeight: CGFloat = 48
    static let height: CGFloat = 20

    var body: some View {
        if state.surface == .app { rail } else { line }
    }

    private var rail: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.R.well, style: .continuous)
        return HStack(spacing: Theme.S.s) {
            Wordmark(font: Theme.face(19), tracking: 5)
            Spacer(minLength: Theme.S.s)
            trailing(.regular)
        }
        .padding(.horizontal, Theme.S.l)
        .frame(height: FaceHeader.railHeight)
        .background(Theme.vertical([(Theme.hex(0x303033), 0), (Theme.hex(0x232325), 1)]).clipShape(shape))
        .innerShadow(shape, Color.white.opacity(0.11), blur: 0, y: 1)
        .ring(radius: Theme.R.well, spread: 1, Color.black.opacity(0.6))
        .dropShadow(radius: Theme.R.well, Color.black.opacity(0.4), blur: 4, y: 2)
    }

    private var line: some View {
        HStack(spacing: Theme.S.s) {
            KeyGlyph().frame(width: 22, height: 13)
            Wordmark(font: Font.custom("HelveticaNeue-Medium", size: 12), tracking: 3)
            Spacer(minLength: Theme.S.s)
            trailing(.compact)
        }
        .frame(height: FaceHeader.height)
    }

    private func trailing(_ metrics: StatusLegend.Metrics) -> some View {
        HStack(spacing: Theme.S.s) {
            StatusLegend(status: .of(state), metrics: metrics)
            HelpChip(on: state.help, action: onHelp)
        }
    }
}

struct Wordmark: View {
    let font: Font
    let tracking: CGFloat

    var body: some View {
        Text(Brand.wordmark).font(font).tracking(tracking)
            .foregroundColor(Theme.hex(0xcdcdcf))
            .lineLimit(1).fixedSize()
            .accessibility(label: Text(Brand.name))
            .helpBlocker()
    }
}

struct FaceNav: View {
    struct Item {
        let title: String
        let label: String
        let tip: HelpTip
        var enabled = true
        var on = false
        var swatch = false
        var menu = false
        let action: () -> Void
    }

    static let height: CGFloat = 24
    let items: [Item]

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.R.key, style: .continuous)
        HStack(spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                if i > 0 { Rectangle().fill(Theme.hex(0x2b2b2d)).frame(width: 1) }
                FaceNavButton(item: it)
            }
        }
        .frame(height: FaceNav.height)
        .background(shape.fill(Theme.hex(0x101011)))
        .ring(radius: Theme.R.key, spread: 1, Theme.black)
        .background(shape.fill(Color.white.opacity(0.06)).offset(y: 1).padding(-1))
    }
}

private struct FaceNavButton: View {
    @Environment(\.palette) private var palette
    let item: FaceNav.Item
    @State private var hover = false

    var body: some View {
        Button(action: { if item.enabled { item.action() } }) {
            HStack(spacing: Theme.S.xs) {
                if item.swatch {
                    RoundedRectangle(cornerRadius: 2, style: .continuous).fill(palette.amber).frame(width: 8, height: 8)
                }
                Text(item.title).captionStyle().lineLimit(1).fixedSize()
                if item.menu {
                    Image(systemName: "chevron.down").font(.system(size: 7, weight: .bold))
                        .foregroundColor(item.enabled ? palette.a2 : palette.a4)
                }
            }
            .foregroundColor(!item.enabled ? Theme.textFaint : item.on || hover ? palette.a1 : palette.capLegend())
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainButtonStyle())
        .onHover { hover = $0 }
        .animation(Theme.Motion.hover, value: hover)
        .pointingHand()
        .accessibility(label: Text(item.label))
        .accessibility(addTraits: item.on ? .isSelected : [])
        .helpTip(item.tip)
    }
}

enum AppStatus: Equatable {
    case ready, working, failed, live(String)

    static func of(_ s: PocketState) -> AppStatus {
        if s.listening { return .live(s.source.uppercased()) }
        switch s.readout {
        case .working: return .working
        case .error: return .failed
        case .doctor(let r): return r.outcome == .failed ? .failed : .ready
        default: return .ready
        }
    }

    var word: String {
        switch self {
        case .ready: return "READY"
        case .working: return "WORKING"
        case .failed: return "FAILED"
        case .live(let source): return "LIVE · \(source)"
        }
    }

    var shape: Lamp { self == .ready ? .locked : .listening }

    struct Look: Equatable {
        let text: Color
        let lamp: Color
        let glow: Color
    }

    func look(_ palette: Palette) -> Look {
        let l: Look = {
            switch self {
            case .ready: return Look(text: Theme.greenText, lamp: Theme.green, glow: Theme.green)
            case .working, .live: return Look(text: palette.amber, lamp: palette.amber, glow: palette.amber)
            case .failed: return Look(text: Theme.redText, lamp: Theme.red, glow: Theme.red)
            }
        }()
        return palette.highContrast ? Look(text: l.text, lamp: l.lamp, glow: .clear) : l
    }
}

struct StatusLegend: View {
    @Environment(\.palette) private var palette
    let status: AppStatus
    var metrics: Metrics = .regular

    struct Metrics: Equatable {
        let lampSide: CGFloat
        let gap: CGFloat
        let maxWidth: CGFloat
        let glowRadius: CGFloat

        static let regular = Metrics(lampSide: 8, gap: Theme.S.s, maxWidth: 200, glowRadius: 4)
        static let compact = Metrics(lampSide: 7, gap: 6, maxWidth: 160, glowRadius: 3)
    }

    var body: some View {
        let look = status.look(palette)
        let shape = LampShape(lamp: status.shape)
        return HStack(spacing: metrics.gap) {
            shape.fill(look.lamp)
                .overlay(shape.stroke(Color.white.opacity(0.6), lineWidth: 0.5).blur(radius: 0.5).clipShape(shape))
                .frame(width: metrics.lampSide, height: metrics.lampSide)
                .accentGlow(HouseGlow.Full.led, active: look.glow != .clear, color: look.glow)
            Text(status.word).labelStyle().foregroundColor(look.text)
                .lineLimit(1).truncationMode(.middle).frame(maxWidth: metrics.maxWidth, alignment: .trailing)
                .fixedSize(horizontal: true, vertical: false)
        }
        .accessibilityElement(children: .ignore)
        .accessibility(label: Text("Status: \(status.word.lowercased())"))
        .helpTip(HelpText.status)
    }
}
