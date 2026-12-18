import AppKit
import Combine
import SwiftUI

final class PermissionGuide: NSObject, NSWindowDelegate {
    static let shared = PermissionGuide()

    let model: PermissionGuideModel
    private var window: NSWindow?
    private var timer: Timer?
    private var resizing: AnyCancellable?

    private static let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || NSClassFromString("XCTestCase") != nil

    init(model: PermissionGuideModel = PermissionGuideModel()) {
        self.model = model
    }

    func atLaunch() {
        guard !PermissionGuide.testing else { return }
        guard model.launch() else { return }
        show()
        startPolling()
    }

    func need(_ kind: PermissionKind, why: String) {
        guard !PermissionGuide.testing else { return }
        DispatchQueue.main.async {
            guard self.model.ask(kind, why: why) else { return }
            self.show()
            self.startPolling()
        }
    }

    func openOverview(why: String) {
        guard !PermissionGuide.testing else { return }
        model.overview(why: why)
        show()
        startPolling()
    }

    private func show() {
        if window == nil {
            let host = NSHostingView(rootView: PermissionGuideView(model: model, close: { [weak self] in self?.close() }))
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: PermissionGuideView.size(model)),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.title = "Permissions"
            w.titlebarAppearsTransparent = true
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = NSColor(srgbRed: 8 / 255, green: 8 / 255, blue: 10 / 255, alpha: 1)
            w.tabbingMode = .disallowed
            w.delegate = self
            w.contentView = host
            w.center()
            window = w
            resizing = model.$focus.combineLatest(model.$current)
                .map { PermissionGuideView.size(focus: $0, current: $1) }
                .removeDuplicates()
                .receive(on: DispatchQueue.main)
                .sink { [weak self] size in self?.window?.setContentSize(size) }
        }
        window?.setContentSize(PermissionGuideView.size(model))
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func startPolling() {
        timer?.invalidate()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.model.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    private func close() {
        AppLog.log("permissions: closed by the user (\(model.current.map { "\($0.rawValue) still off" } ?? "nothing pending"))")
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        timer?.invalidate()
        timer = nil
        AppLog.log("permissions: window closed")
    }
}

struct PermissionGuideView: View {
    static func size(focus: PermissionKind?, current: PermissionKind?) -> NSSize {
        NSSize(width: 460, height: focus != nil ? 330 : current != nil ? 630 : 530)
    }

    static func size(_ m: PermissionGuideModel) -> NSSize { size(focus: m.focus, current: m.current) }

    @ObservedObject var model: PermissionGuideModel
    @ObservedObject private var help = HelpSettings.shared
    let close: () -> Void
    private var palette: Palette { Palette(accent: AccentSettings.shared.effective) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.S.l) {
            if let k = model.focus { single(k) } else { list }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button(action: close) { SSLCapStyle.label(model.focus != nil && model.current != nil && model.confirming == nil ? "NOT NOW" : "DONE") }
                    .buttonStyle(SSLCapStyle(lit: false, ready: true))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Theme.S.xl)
        .frame(width: Self.size(model).width, height: Self.size(model).height, alignment: .topLeading)
        .environment(\.palette, palette)
        .environment(\.helpMode, help.isOn)
        .helpTipLayer()
    }

    @ViewBuilder private func single(_ k: PermissionKind) -> some View {
        Text(k.feature)
            .font(Theme.T.title).foregroundColor(palette.a1)
            .helpTip(HelpText.permissionGuide)
        row(k)
    }

    @ViewBuilder private var list: some View {
        Text("Permissions · all optional")
            .font(Theme.T.title).foregroundColor(palette.a1)
            .helpTip(HelpText.permissionGuide)
        ForEach(model.order, id: \.self) { k in row(k) }
    }

    @ViewBuilder private func row(_ k: PermissionKind) -> some View {
        let on = model.status[k] == .granted
        let isCurrent = model.current == k && model.confirming != k
        VStack(alignment: .leading, spacing: Theme.S.s) {
            HStack(spacing: Theme.S.s) {
                Text(on ? "✓" : "○").font(Theme.T.value).foregroundColor(color(k))
                Text(k.title).font(Theme.T.value).foregroundColor(Theme.textHi)
                Spacer()
                Text(model.rowText(k).uppercased()).captionStyle().foregroundColor(color(k))
            }
            if let sub = k.subtitle() {
                Text("› \(sub)").font(Theme.T.note).foregroundColor(Theme.textHi)
            }
            HStack(alignment: .center, spacing: Theme.S.s) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(k.bullets, id: \.self) { b in
                        Text("• \(b)").font(Theme.T.note).foregroundColor(Theme.textLo)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer()
                if !on && !isCurrent && model.focus == nil {
                    Button(action: { model.allow(k) }) { SSLCapStyle.label("ALLOW") }
                        .buttonStyle(SSLCapStyle(lit: false, ready: true))
                    if model.answers[k] != .skipped {
                        Button(action: { model.skip(k) }) { SSLCapStyle.label("SKIP") }
                            .buttonStyle(SSLCapStyle(lit: false, ready: true))
                    }
                }
            }
            if model.confirming == k {
                Text(k.granted).font(Theme.T.note).foregroundColor(Theme.greenText)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isCurrent {
                if model.awaitingPrompt {
                    Text("Click Allow in the macOS pop-up.").font(Theme.T.note).foregroundColor(Theme.textHi)
                } else {
                    Text(k.instruction).font(Theme.T.note).foregroundColor(Theme.textHi)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: Theme.S.s) {
                        Button(action: model.openSettings) { SSLCapStyle.label("OPEN SYSTEM SETTINGS") }
                            .buttonStyle(SSLCapStyle(lit: true))
                        if model.offersRelaunch {
                            Button(action: model.relaunch) { SSLCapStyle.label("QUIT & REOPEN") }
                                .buttonStyle(SSLCapStyle(lit: false, ready: true))
                        }
                    }
                    if let extra = k.addByHand {
                        Text(extra).font(Theme.T.note).foregroundColor(Theme.textLo)
                    }
                    if model.offersRelaunch {
                        Text("Still waiting? Quit & reopen Beat Key.")
                            .font(Theme.T.note).foregroundColor(Theme.textLo)
                    }
                }
                if model.openFailed {
                    Text("Couldn't open System Settings. Privacy & Security › \(k.title).")
                        .font(Theme.T.note).foregroundColor(Theme.redText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(Theme.S.m)
        .background(RoundedRectangle(cornerRadius: Theme.R.well, style: .continuous)
            .fill(isCurrent ? palette.a5 : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: Theme.R.well, style: .continuous)
            .stroke(isCurrent ? palette.a4 : Theme.textFaint.opacity(0.4), lineWidth: 1))
        .helpTip(HelpText.permission(k))
    }

    private func color(_ k: PermissionKind) -> Color {
        if model.status[k] == .granted { return Theme.greenText }
        return model.current == k ? palette.a1 : Theme.textLo
    }
}
