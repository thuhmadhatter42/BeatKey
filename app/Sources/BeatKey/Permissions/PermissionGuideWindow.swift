import AppKit
import SwiftUI

final class PermissionGuide: NSObject, NSWindowDelegate {
    static let shared = PermissionGuide()

    let model: PermissionGuideModel
    private var window: NSWindow?
    private var timer: Timer?

    private static let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || NSClassFromString("XCTestCase") != nil

    init(model: PermissionGuideModel = PermissionGuideModel()) {
        self.model = model
    }

    func resumeAfterRelaunch() {
        guard let k = model.resumeAt else {
            AppLog.log("permissions: nothing asked at launch")
            return
        }
        model.resumeAt = nil
        AppLog.log("permissions: resuming \(k.rawValue) after Quit & Reopen")
        guard !PermissionGuide.testing else { return }
        if !model.ask(k, why: "relaunch resume") { model.overview(why: "relaunch resume, \(k.rawValue) now on") }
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
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: PermissionGuideView.size(model.focus)),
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
        }
        window?.setContentSize(PermissionGuideView.size(model.focus))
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
    static func size(_ focus: PermissionKind?) -> NSSize { NSSize(width: 460, height: focus == nil ? 420 : 350) }

    @ObservedObject var model: PermissionGuideModel
    @ObservedObject private var help = HelpSettings.shared
    let close: () -> Void
    private var palette: Palette { Palette(accent: AccentSettings.shared.effective) }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.S.l) {
            if let k = model.focus { single(k) } else { overview }
            Spacer(minLength: 0)
            HStack {
                Spacer()
                Button(action: close) { SSLCapStyle.label(model.current != nil && model.confirming == nil ? "NOT NOW" : "DONE") }
                    .buttonStyle(SSLCapStyle(lit: false, ready: true))
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Theme.S.xl)
        .frame(width: Self.size(model.focus).width, height: Self.size(model.focus).height, alignment: .topLeading)
        .environment(\.palette, palette)
        .environment(\.helpMode, help.isOn)
        .helpTipLayer()
    }

    @ViewBuilder private func single(_ k: PermissionKind) -> some View {
        Text(k.feature)
            .font(Theme.T.title).foregroundColor(palette.a1)
            .helpTip(HelpText.permissionGuide)
        Text(model.status[k] == .granted ? k.granted : "Beat Key needs one Mac permission for this.")
            .font(Theme.T.note).foregroundColor(Theme.textLo)
        row(k, open: true)
    }

    @ViewBuilder private var overview: some View {
        Text("Permissions")
            .font(Theme.T.title).foregroundColor(palette.a1)
            .helpTip(HelpText.permissionGuide)
        Text("Beat Key asks for each one only when you first use what needs it.")
            .font(Theme.T.note).foregroundColor(Theme.textLo)
        ForEach(PermissionGuideModel.order, id: \.self) { k in row(k, open: false) }
    }

    @ViewBuilder private func row(_ k: PermissionKind, open: Bool) -> some View {
        let on = model.status[k] == .granted
        let isCurrent = open && model.current == k && model.confirming != k
        VStack(alignment: .leading, spacing: Theme.S.s) {
            HStack(spacing: Theme.S.s) {
                Text(on ? "✓" : "○").font(Theme.T.value).foregroundColor(color(k))
                Text(k.title).font(Theme.T.value).foregroundColor(Theme.textHi)
                Spacer()
                Text(model.rowText(k).uppercased()).captionStyle().foregroundColor(color(k))
            }
            if !open {
                HStack(spacing: Theme.S.s) {
                    Text("Used by \(k.feature).").font(Theme.T.note).foregroundColor(Theme.textLo)
                    Spacer()
                    if !on {
                        Button(action: { _ = model.ask(k, why: "permissions window") }) { SSLCapStyle.label("ALLOW") }
                            .buttonStyle(SSLCapStyle(lit: false, ready: true))
                    }
                }
            } else if isCurrent {
                Text(k.why).font(Theme.T.note).foregroundColor(Theme.textLo)
                    .fixedSize(horizontal: false, vertical: true)
                if model.awaitingPrompt {
                    Text("Click Allow in the macOS pop-up.").font(Theme.T.note).foregroundColor(Theme.textHi)
                } else {
                    Text(k.instruction).font(Theme.T.note).foregroundColor(Theme.textHi)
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
                        Text("Turned it on and still waiting? macOS may need Beat Key to reopen first.")
                            .font(Theme.T.note).foregroundColor(Theme.textLo)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if model.openFailed {
                    Text("Could not open System Settings. Open it yourself: Privacy & Security › \(k.title).")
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
