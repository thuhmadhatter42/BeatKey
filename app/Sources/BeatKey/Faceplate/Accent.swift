import AppKit
import SwiftUI

final class AccentSettings: ObservableObject {
    static let key = "accentColor"
    static let shared = AccentSettings()
    private let defaults: UserDefaults
    static let minInterval = 1.0 / 30

    @Published private(set) var picked: Accent = .amber
    @Published private(set) var effective: Accent = .amber
    @Published var panelOpen = false
    private(set) var clamped = false

    private var pending: Accent?
    private var lastApply = Date.distantPast

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = AccentSettings.load(defaults)
        apply(stored ?? .amber, persist: false)
    }

    static func load(_ d: UserDefaults) -> Accent? {
        guard let raw = d.object(forKey: key) else { return nil }
        guard let a = raw as? [Double], a.count == 3, a.allSatisfy({ $0.isFinite }) else {
            AppLog.log("accent: stored \(key) unreadable (\(raw)), using amber")
            return nil
        }
        return Accent(a[0], a[1], a[2])
    }

    func set(_ a: Accent) { pending = nil; apply(a, persist: true) }

    func reset() {
        pending = nil
        apply(.amber, persist: false)
        defaults.removeObject(forKey: AccentSettings.key)
        AppLog.log("accent: reset to amber")
    }

    func drag(_ a: Accent) {
        let wait = AccentSettings.minInterval - Date().timeIntervalSince(lastApply)
        if wait <= 0 { set(a); return }
        let scheduled = pending != nil
        pending = a
        if !scheduled {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
                guard let self = self, let p = self.pending else { return }
                self.set(p)
            }
        }
    }

    private func apply(_ a: Accent, persist: Bool) {
        let (shown, wasClamped) = a.readable()
        if wasClamped && !clamped {
            AppLog.log("accent: \(a.described) too dark for the LCD (\(String(format: "%.1f", a.contrast(with: .lcd))):1), shown as \(shown.described)")
        }
        clamped = wasClamped
        lastApply = Date()
        if picked != a { picked = a }
        if effective != shown { effective = shown }
        if persist {
            defaults.set([a.r, a.g, a.b], forKey: AccentSettings.key)
        }
    }
}

final class AccentPanel: NSObject {
    static let shared = AccentPanel()
    private var closeObserver: Any?
    private let settings: AccentSettings

    init(settings: AccentSettings = .shared) { self.settings = settings }

    func toggle() {
        if settings.panelOpen { NSColorPanel.shared.close() } else { open() }
    }

    func open() {
        let p = NSColorPanel.shared
        p.mode = .wheel
        p.showsAlpha = false
        p.isContinuous = true
        p.setTarget(nil); p.setAction(nil)
        p.color = settings.picked.nsColor
        p.setTarget(self)
        p.setAction(#selector(changed(_:)))
        p.accessoryView = resetView()
        p.title = "\(Brand.name) Colour"
        if closeObserver == nil {
            closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: p,
                                                                   queue: .main) { [weak self] _ in self?.closed() }
        }
        NSApp.activate(ignoringOtherApps: true)
        p.orderFront(nil)
        settings.panelOpen = true
        AppLog.log("accent: colour panel open (\(settings.picked.described))")
    }

    @objc private func changed(_ sender: NSColorPanel) {
        guard let a = Accent(sender.color) else {
            AppLog.log("accent: panel colour \(sender.color) has no sRGB form, ignored")
            return
        }
        settings.drag(a)
    }

    @objc private func resetPressed(_ sender: Any?) {
        let p = NSColorPanel.shared
        p.setTarget(nil); p.setAction(nil)
        p.color = Accent.amber.nsColor
        p.setTarget(self); p.setAction(#selector(changed(_:)))
        settings.reset()
    }

    private func closed() {
        let p = NSColorPanel.shared
        p.setTarget(nil); p.setAction(nil)
        p.accessoryView = nil
        if let o = closeObserver { NotificationCenter.default.removeObserver(o); closeObserver = nil }
        settings.panelOpen = false
        AppLog.log("accent: colour panel closed, \(settings.picked.described)"
                   + (settings.clamped ? " (shown as \(settings.effective.described))" : ""))
    }

    private func resetView() -> NSView {
        let b = NSButton(title: "Reset to Amber", target: self, action: #selector(resetPressed(_:)))
        b.bezelStyle = .rounded
        b.controlSize = .small
        b.sizeToFit()
        let v = NSView(frame: NSRect(x: 0, y: 0, width: b.frame.width + 16, height: b.frame.height + 12))
        b.setFrameOrigin(NSPoint(x: 8, y: 6))
        v.addSubview(b)
        return v
    }
}

/// A surface's root (the window, the pocket, the Mini): the one place the two settings enter.
/// Observing them here means a new colour re-runs only this modifier; SwiftUI then redraws the
/// views that read `\.palette`, keeping every view's identity and state.
struct PaletteRoot: ViewModifier {
    @ObservedObject var accent: AccentSettings
    @ObservedObject var display: DisplaySettings

    func body(content: Content) -> some View {
        content.environment(\.palette, Palette(accent: accent.effective, highContrast: display.highContrast))
    }
}

extension View {
    /// Fills `\.palette` for everything below from the two settings objects.
    func paletteRoot(_ accent: AccentSettings = .shared, display: DisplaySettings) -> some View {
        modifier(PaletteRoot(accent: accent, display: display))
    }
}
