import AppKit
import SwiftUI

extension View {
    func recessedField() -> some View {
        let shape = RoundedRectangle(cornerRadius: Theme.R.well, style: .continuous)
        return frame(height: Theme.H.lg)
            .background(Theme.panelDeep.clipShape(shape))
            .innerShadow(shape, Color.black.opacity(0.9), blur: 5, y: 2)
            .ring(radius: Theme.R.well, spread: 1, Theme.black)
            .background(shape.fill(Color.white.opacity(0.05)).offset(y: 1).padding(-1))
    }
}

struct LinkField<Trailing: View>: View {
    @Environment(\.palette) private var palette
    @Binding var text: String
    @Binding var focused: Bool
    let onSubmit: () -> Void
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.R.well, style: .continuous)
        HStack(spacing: Theme.S.xs) {
            field
            trailing()
        }
            .padding(.horizontal, 9)
            .recessedField()
            .overlay(shape.stroke(palette.a3, lineWidth: 2).padding(-2)
                .opacity(focused && text.isEmpty ? 1 : 0))
            .helpTip(HelpText.linkField)
    }

    @ViewBuilder private var field: some View {
        if Pocket.snapshot {
            Text(text.isEmpty ? "Enter YouTube link here" : text)
                .font(Theme.T.body)
                .foregroundColor(text.isEmpty ? Theme.textLo : Theme.textHi)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            URLTextField(text: $text, focused: $focused, onSubmit: onSubmit)
        }
    }
}

struct AudioPickField: View {
    @Environment(\.palette) private var palette
    let label: String?
    @Binding var focused: Bool
    let onOpen: () -> Void
    let onSubmit: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.R.well, style: .continuous)
        HStack(spacing: 8) {
            Text(label ?? "Open Audio...")
                .font(Theme.T.body)
                .foregroundColor(label == nil ? Theme.textLo : Theme.textHi)
                .lineLimit(1).truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("···").labelStyle()
                .foregroundColor(palette.a2)
        }
        .padding(.horizontal, 12)
        .recessedField()
        .overlay(Pocket.snapshot ? nil : PickControl(focused: $focused, onOpen: onOpen, onSubmit: onSubmit))
        .overlay(shape.stroke(palette.a3, lineWidth: 2).padding(-2).opacity(focused ? 1 : 0)
            .allowsHitTesting(false))
        .pointingHand()
    }
}

struct PickControl: NSViewRepresentable {
    @Binding var focused: Bool
    let onOpen: () -> Void
    let onSubmit: () -> Void

    func makeNSView(context: Context) -> PickNSView {
        let v = PickNSView()
        v.setAccessibilityElement(true)
        v.setAccessibilityRole(.button)
        v.setAccessibilityLabel("Open audio file")
        update(v)
        return v
    }
    func updateNSView(_ v: PickNSView, context: Context) { update(v) }

    private func update(_ v: PickNSView) {
        v.onOpen = onOpen
        v.onSubmit = onSubmit
        let binding = $focused
        v.onFocus = { f in if binding.wrappedValue != f { DispatchQueue.main.async { binding.wrappedValue = f } } }
    }
}

final class PickNSView: NSView {
    var onOpen: (() -> Void)?
    var onSubmit: (() -> Void)?
    var onFocus: ((Bool) -> Void)?

    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }
    override func becomeFirstResponder() -> Bool { onFocus?(true); return true }
    override func resignFirstResponder() -> Bool { onFocus?(false); return true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        onOpen?()
    }
    override func keyDown(with e: NSEvent) {
        switch e.keyCode {
        case 36, 76: onSubmit?()
        case 49: onOpen?()
        default: super.keyDown(with: e)
        }
    }
    override func accessibilityPerformPress() -> Bool { onOpen?(); return true }
}

struct URLTextField: NSViewRepresentable {
    @Binding var text: String
    @Binding var focused: Bool
    let onSubmit: () -> Void
    @Environment(\.palette) private var palette

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> AmberCaretField {
        let f = AmberCaretField()
        f.isBordered = false
        f.drawsBackground = false
        f.focusRingType = .none
        f.font = Theme.nsFace(Theme.T.valueSize)
        f.textColor = NSColor(srgbRed: 238 / 255, green: 238 / 255, blue: 242 / 255, alpha: 0.9)
        f.cell?.isScrollable = true
        f.cell?.wraps = false
        f.cell?.lineBreakMode = .byClipping
        f.placeholderAttributedString = NSAttributedString(string: "Enter YouTube link here", attributes: [
            .font: Theme.nsFace(Theme.T.valueSize),
            .foregroundColor: NSColor(srgbRed: 235 / 255, green: 235 / 255, blue: 240 / 255, alpha: 0.5),
            
        ])
        f.delegate = context.coordinator
        f.onFocus = { context.coordinator.setFocused(true) }
        f.setAccessibilityLabel("YouTube link")
        f.unregisterDraggedTypes()
        f.caret = palette.amberNS
        return f
    }

    func updateNSView(_ f: AmberCaretField, context: Context) {
        context.coordinator.parent = self
        if f.stringValue != text { f.stringValue = text }
        if f.caret != palette.amberNS { f.caret = palette.amberNS }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: URLTextField
        init(_ p: URLTextField) { parent = p }

        func setFocused(_ v: Bool) {
            if parent.focused != v { DispatchQueue.main.async { self.parent.focused = v } }
        }
        func controlTextDidChange(_ n: Notification) {
            guard let f = n.object as? NSTextField else { return }
            parent.text = f.stringValue
        }
        func controlTextDidEndEditing(_ n: Notification) { setFocused(false) }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
            if sel == #selector(NSResponder.insertNewline(_:)) {
                parent.onSubmit()
                return true
            }
            return false
        }
    }
}

final class AmberCaretField: NSTextField {
    var onFocus: (() -> Void)?
    var caret: NSColor = Accent.amber.nsColor {
        didSet { (currentEditor() as? NSTextView)?.insertionPointColor = caret }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            (currentEditor() as? NSTextView)?.insertionPointColor = caret
            onFocus?()
        }
        return ok
    }
}

struct SSLCapStyle: ButtonStyle {
    var lit = false
    var on = false
    var ready = false
    var stop = false
    var height: CGFloat = SSLCapStyle.height
    var padding: CGFloat = SSLCapStyle.sidePadding

    static let height: CGFloat = Theme.H.lg
    static let sidePadding: CGFloat = 10
    static let ring: CGFloat = 1

    static func label(_ s: String) -> Text { Text(s).labelStyle() }

    func makeBody(configuration: Configuration) -> some View {
        CapBody(label: configuration.label, pressed: configuration.isPressed, style: self)
    }
}

private struct CapBody<Label: View>: View {
    @Environment(\.palette) private var palette
    let label: Label
    let pressed: Bool
    let style: SSLCapStyle
    @State private var hover = false

    var body: some View {
        let r = Theme.R.key
        let shape = RoundedRectangle(cornerRadius: r, style: .continuous)
        return label
            .foregroundColor(legend)
            .padding(.horizontal, style.padding)
            .frame(height: style.height)
            .background(fill.clipShape(shape))
            .innerShadow(shape, pressed ? Color.black.opacity(0.6) : Color.white.opacity(style.lit ? 0.4 : 0.14),
                         blur: pressed ? 4 : 0, y: pressed ? 2 : 1)
            .ring(radius: r, spread: SSLCapStyle.ring, Theme.black)
            .background(shape.fill(Color.black.opacity(0.5)).padding(-SSLCapStyle.ring).offset(y: 2).blur(radius: 1.5))
            .background(shape.fill(Theme.black).paletteGlow(radius: 5, opacity: 0.3, palette, active: style.lit))
            .contentShape(shape)
            .onHover { hover = $0 }
            .animation(Theme.Motion.hover, value: hover)
    }

    private var legend: Color {
        if style.stop { return Theme.stopCap.legend }
        if style.lit { return palette.accent.litCap.legend.color }
        if style.on { return palette.a1 }
        guard style.ready else { return palette.capLegend().opacity(palette.highContrast ? 0.7 : 0.45) }
        return palette.capLegend(hover: hover)
    }

    private var fill: LinearGradient {
        if style.stop {
            let c = Theme.stopCap
            return pressed ? Theme.vertical([(c.bottom, 0), (c.mid, 1)])
                           : Theme.vertical([(c.top, 0), (c.mid, 0.4), (c.bottom, 1)])
        }
        if style.lit {
            let c = palette.accent.litCap
            return pressed ? Theme.vertical([(c.bottom.color, 0), (c.mid.color, 1)])
                           : Theme.vertical([(c.top.color, 0), (c.mid.color, 0.4), (c.bottom.color, 1)])
        }
        return pressed ? Theme.vertical([(Theme.capLow, 0), (Theme.capMid, 1)])
                       : Theme.vertical([(Theme.capTop, 0), (Theme.capMid, 0.45), (Theme.capLow, 1)])
    }
}
