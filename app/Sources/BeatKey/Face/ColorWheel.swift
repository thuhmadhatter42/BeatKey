import SwiftUI

struct WheelColor: Equatable {
    var hue: Double
    var saturation: Double
    var value: Double

    init(hue: Double, saturation: Double, value: Double) {
        self.hue = hue
        self.saturation = saturation
        self.value = value
    }

    init(_ a: Accent) {
        let high = max(a.r, a.g, a.b), low = min(a.r, a.g, a.b), span = high - low
        let sixth: Double
        if span == 0 { sixth = 0 }
        else if high == a.r { sixth = (a.g - a.b) / span }
        else if high == a.g { sixth = (a.b - a.r) / span + 2 }
        else { sixth = (a.r - a.g) / span + 4 }
        self.init(hue: (sixth * 60 + 360).truncatingRemainder(dividingBy: 360), saturation: high == 0 ? 0 : span / high, value: high / 255)
    }

    var accent: Accent {
        func channel(_ n: Double) -> Double {
            let k = (n + hue / 60).truncatingRemainder(dividingBy: 6)
            return 255 * (value - value * saturation * max(0, min(k, 4 - k, 1)))
        }
        return Accent(channel(5), channel(3), channel(1))
    }

    func aimed(at p: CGPoint, side: CGFloat) -> WheelColor {
        let x = Double(p.x / side * 2 - 1), y = Double(1 - p.y / side * 2)
        var c = self
        c.saturation = min(1, hypot(x, y))
        if c.saturation > 0 { c.hue = (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360) }
        return c
    }

    func position(side: CGFloat) -> CGPoint {
        let a = hue * .pi / 180, r = Double(side) / 2
        return CGPoint(x: r + r * saturation * cos(a), y: r - r * saturation * sin(a))
    }
}

struct ColorWheelPanel: View {
    let pick: (Accent, Bool) -> Void
    let dismiss: () -> Void
    @Environment(\.palette) private var palette
    @State private var color: WheelColor

    static let side: CGFloat = 176
    static let knob: CGFloat = 14

    init(picked: Accent, pick: @escaping (Accent, Bool) -> Void, dismiss: @escaping () -> Void) {
        self.pick = pick
        self.dismiss = dismiss
        _color = State(initialValue: WheelColor(picked))
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.R.well, style: .continuous)
        VStack(spacing: Theme.S.m) {
            HStack {
                Text("COLOR").captionStyle().foregroundColor(palette.capLegend())
                Spacer(minLength: 0)
                Button(action: dismiss) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundColor(palette.capLegend())
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }
                .buttonStyle(PlainButtonStyle())
                .pointingHand()
                .accessibility(label: Text("Close the color wheel"))
            }
            .frame(height: 20)
            wheel
            brightness
            Button(action: { change(WheelColor(.amber), done: true) }) {
                SSLCapStyle.label("RESET TO AMBER").frame(maxWidth: .infinity)
            }
            .buttonStyle(SSLCapStyle(ready: true))
        }
        .padding(Theme.S.m)
        .frame(width: ColorWheelPanel.side + Theme.S.m * 2)
        .background(shape.fill(Plate.raised.color).shadow(color: Color.black.opacity(0.7), radius: 10, y: 5))
        .ring(radius: Theme.R.well, spread: 1, Plate.hairline.color)
        .contentShape(shape)
        .accessibilityElement(children: .contain)
        .accessibility(label: Text("Display color"))
    }

    private func change(_ c: WheelColor, done: Bool) {
        color = c
        pick(c == WheelColor(.amber) ? .amber : c.accent, done)
    }

    private func knob(_ fill: Color) -> some View {
        Circle().fill(fill)
            .overlay(Circle().strokeBorder(Color.white, lineWidth: 2))
            .overlay(Circle().strokeBorder(Color.black.opacity(0.5), lineWidth: 1).padding(-1))
            .frame(width: ColorWheelPanel.knob, height: ColorWheelPanel.knob)
    }

    private func drag(_ to: @escaping (CGPoint) -> WheelColor) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { change(to($0.location), done: false) }
            .onEnded { change(to($0.location), done: true) }
    }

    private var wheel: some View {
        let side = ColorWheelPanel.side
        let hues: [Color] = [.init(red: 1, green: 0, blue: 0), .init(red: 1, green: 0, blue: 1), .init(red: 0, green: 0, blue: 1),
                             .init(red: 0, green: 1, blue: 1), .init(red: 0, green: 1, blue: 0), .init(red: 1, green: 1, blue: 0),
                             .init(red: 1, green: 0, blue: 0)]
        return ZStack {
            Circle().fill(AngularGradient(gradient: Gradient(colors: hues), center: .center))
            Circle().fill(RadialGradient(gradient: Gradient(colors: [.white, Color.white.opacity(0)]), center: .center, startRadius: 0, endRadius: side / 2))
            Circle().fill(Color.black.opacity(0.65 * (1 - color.value)))
            knob(color.accent.color).position(color.position(side: side))
        }
        .frame(width: side, height: side)
        .contentShape(Circle())
        .gesture(drag { color.aimed(at: $0, side: side) })
        .accessibilityElement(children: .ignore)
        .accessibility(label: Text("Color wheel"))
        .accessibility(value: Text("Hue \(Int(color.hue)) degrees"))
        .accessibilityAdjustableAction { way in
            var c = color
            c.hue = (c.hue + (way == .increment ? 15 : 345)).truncatingRemainder(dividingBy: 360)
            change(c, done: true)
        }
    }

    private var brightness: some View {
        let width = ColorWheelPanel.side, run = width - ColorWheelPanel.knob
        let pure = WheelColor(hue: color.hue, saturation: color.saturation, value: 1).accent.color
        func lit(_ v: Double) -> WheelColor { WheelColor(hue: color.hue, saturation: color.saturation, value: min(1, max(0, v))) }
        return ZStack(alignment: .leading) {
            Capsule().fill(LinearGradient(gradient: Gradient(colors: [.black, pure]), startPoint: .leading, endPoint: .trailing))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
                .frame(height: 12)
            knob(.white).offset(x: run * CGFloat(color.value))
        }
        .frame(width: width, height: 18)
        .contentShape(Rectangle())
        .gesture(drag { lit(Double(($0.x - ColorWheelPanel.knob / 2) / run)) })
        .accessibilityElement(children: .ignore)
        .accessibility(label: Text("Brightness"))
        .accessibility(value: Text("\(Int(color.value * 100)) percent"))
        .accessibilityAdjustableAction { change(lit(color.value + ($0 == .increment ? 0.1 : -0.1)), done: true) }
    }
}
