import AppKit
import Combine
import SwiftUI

final class PermissionGuide: NSObject, NSWindowDelegate {
    static let shared = PermissionGuide()

    let model: PermissionGuideModel
    private var window: NSWindow?
    private var resizing: AnyCancellable?
    private let events = PermissionEvents()

    private static let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
        || NSClassFromString("XCTestCase") != nil

    init(model: PermissionGuideModel = PermissionGuideModel()) {
        self.model = model
    }

    func atLaunch() {
        guard !PermissionGuide.testing else { return }
        guard model.launch() else { return }
        show()
    }

    func need(_ kind: PermissionKind, why: String) {
        guard !PermissionGuide.testing else { return }
        DispatchQueue.main.async {
            guard self.model.ask(kind, why: why) else { return }
            self.show()
        }
    }

    func openOverview(why: String) {
        guard !PermissionGuide.testing else { return }
        model.overview(why: why)
        show()
    }

    static func rootView(model: PermissionGuideModel, close: @escaping () -> Void) -> some View {
        PermissionGuideView(model: model, close: close).paletteRoot(display: .shared)
    }

    private func show() {
        if window == nil {
            let host = NSHostingView(rootView: Self.rootView(model: model, close: { [weak self] in self?.close() }))
            let w = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                             styleMask: [.titled, .closable], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.title = "Permissions"
            w.titlebarAppearsTransparent = true
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = Plate.backdrop.nsColor
            w.tabbingMode = .disallowed
            w.delegate = self
            w.contentView = host
            w.center()
            window = w
            AppLog.log("permissions: window built in \(AccentSettings.shared.effective.described), High Contrast \(DisplaySettings.shared.highContrast ? "on" : "off")")
            resizing = model.objectWillChange
                .receive(on: DispatchQueue.main)
                .sink { [weak self] _ in self?.fit() }
        }
        fit()
        if let w = window, !events.isListening {
            events.start(window: w) { [model] event in model.reread(event) }
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func fit() {
        guard let w = window, let host = w.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        if w.contentRect(forFrameRect: w.frame).size != size { w.setContentSize(size) }
    }

    private func close() {
        AppLog.log("permissions: closed by the user (\(model.current.map { "\($0.rawValue) still off" } ?? "nothing pending"))")
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        events.stop()
        AppLog.log("permissions: window closed")
    }
}

struct PermissionGuideView: View {
    private static let railBlock = FaceHeader.railInset * 2 + FaceHeader.railHeight
    private static let textInset = StatusLegend.Metrics.regular.lampSide + Theme.S.s

    @ObservedObject var model: PermissionGuideModel
    @ObservedObject private var help = HelpSettings.shared
    let close: () -> Void
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 0) {
            HeaderRail(title: "PERMISSIONS", spoken: "Permissions", trailing: legend)
                .padding(FaceHeader.railInset)
            VStack(spacing: FaceplateFace.padding) {
                panel
                settingsKeys
                Button(action: close) { SSLCapStyle.label(closeWord).lineLimit(1).frame(maxWidth: .infinity) }
                    .buttonStyle(SSLCapStyle(ready: true))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, FaceplateFace.padding)
            .padding(.top, FaceplateFace.topInset(.app) - Self.railBlock)
            .padding(.bottom, FaceplateFace.padding)
        }
        .frame(width: FaceplateFace.frontWidth(.app))
        .fixedSize(horizontal: false, vertical: true)
        .background(FaceplateFace.plate)
        .environment(\.helpMode, help.isOn)
        .helpTipLayer()
    }

    private var closeWord: String {
        model.focus != nil && model.current != nil && model.confirming == nil ? "NOT NOW" : "DONE"
    }

    private var legend: some View {
        LampLegend(lamp: .listening, look: .amber(palette), word: "ALL OPTIONAL")
            .accessibilityElement(children: .ignore)
            .accessibility(label: Text("All optional"))
            .helpTip(HelpText.permissionGuide)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let k = model.focus {
                Text(k.feature.uppercased()).font(Theme.T.title).tracking(Theme.T.titleTracking)
                    .foregroundColor(palette.a1)
                    .padding(.bottom, Theme.S.m)
                row(k)
            } else {
                ForEach(Array(model.order.enumerated()), id: \.element) { i, k in
                    if i > 0 { LCDRule().padding(.vertical, Theme.S.m) }
                    row(k)
                }
            }
        }
        .padding(LCD.padding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .lcdGlass(radius: Theme.R.well)
        .background(LCD.lip(radius: Theme.R.well))
    }

    private func row(_ k: PermissionKind) -> some View {
        VStack(alignment: .leading, spacing: Theme.S.xs) {
            HStack(spacing: Theme.S.s) {
                LampDot(lamp: .listening, color: lampColor(k), glow: lampGlow(k))
                Text(k.title).font(Theme.T.value).foregroundColor(palette.a1).lineLimit(1)
                Spacer(minLength: Theme.S.s)
                answer(k)
            }
            VStack(alignment: .leading, spacing: 2) {
                ForEach(k.bullets, id: \.self) { b in
                    Text("• \(b)").font(Theme.T.note).foregroundColor(palette.a2).lineLimit(1)
                }
            }
            .padding(.leading, Self.textInset)
            detail(k).padding(.leading, Self.textInset)
        }
        .accessibilityElement(children: .contain)
        .accessibility(value: Text(model.rowText(k)))
        .helpTip(HelpText.permission(k))
    }

    private func isCurrent(_ k: PermissionKind) -> Bool { model.current == k && model.confirming != k }
    private func isOn(_ k: PermissionKind) -> Bool { model.status[k] == .granted }

    private func lampColor(_ k: PermissionKind) -> Color {
        if isOn(k) || isCurrent(k) { return palette.a1 }
        return model.answers[k] == .skipped ? palette.a4 : palette.a5
    }

    private func lampGlow(_ k: PermissionKind) -> Color {
        isOn(k) && !palette.highContrast ? palette.amber : .clear
    }

    @ViewBuilder private func answer(_ k: PermissionKind) -> some View {
        if model.focus == nil && !isCurrent(k) {
            SegmentedChips(options: [.init(value: PermissionGuideModel.Answer.allowed, title: "ALLOW", spoken: "Allow"),
                                     .init(value: .skipped, title: "SKIP", spoken: "Skip")],
                           selected: isOn(k) ? .allowed : model.answers[k] == .skipped ? .skipped : nil,
                           onSelect: isOn(k) ? nil : { a in a == .allowed ? model.allow(k) : model.skip(k) })
        } else {
            Text(model.rowText(k).uppercased()).captionStyle().foregroundColor(palette.a1)
        }
    }

    @ViewBuilder private func detail(_ k: PermissionKind) -> some View {
        if model.confirming == k {
            note(k.granted, palette.a1)
        } else if isCurrent(k) {
            if model.awaitingPrompt {
                note("Click Allow in the macOS pop-up.", palette.a1)
            } else {
                note(k.instruction, palette.a1)
                if let extra = k.addByHand { note(extra, palette.a2) }
                if model.offersRelaunch { note("Still waiting? Quit & reopen Beat Key.", palette.a2) }
            }
            if model.openFailed {
                note("Couldn't open System Settings. Privacy & Security › \(k.title).", Theme.redText)
            }
        }
    }

    private func note(_ s: String, _ c: Color) -> some View {
        Text(s).font(Theme.T.note).foregroundColor(c).fixedSize(horizontal: false, vertical: true)
            .padding(.top, Theme.S.xs)
    }

    @ViewBuilder private var settingsKeys: some View {
        if let k = model.current, model.confirming != k, !model.awaitingPrompt {
            HStack(spacing: FaceplateFace.gap) {
                Button(action: model.openSettings) {
                    SSLCapStyle.label("OPEN SYSTEM SETTINGS").lineLimit(1).frame(maxWidth: .infinity)
                }
                .buttonStyle(SSLCapStyle(lit: true))
                if model.offersRelaunch {
                    Button(action: model.relaunch) { SSLCapStyle.label("QUIT & REOPEN").lineLimit(1).frame(maxWidth: .infinity) }
                        .buttonStyle(SSLCapStyle(ready: true))
                }
            }
        }
    }
}
