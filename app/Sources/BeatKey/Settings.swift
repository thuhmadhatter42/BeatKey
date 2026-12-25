import AppKit
import SwiftUI

/// Beat Key › Settings… (⌘,): shortcuts (a door to Quick Keys), Open at Login, listening, display.
struct SettingsView: View {
    @ObservedObject var loginItem: LoginItemSettings
    @ObservedObject var live: LiveSettings
    @ObservedObject var display: DisplaySettings
    @ObservedObject var rename: RenameSettings
    @ObservedObject private var help = HelpSettings.shared
    @ObservedObject private var downloadFormat = DownloadFormatSettings.shared
    @ObservedObject private var linksLog = LinksLogSettings.shared
    @ObservedObject private var keySound = KeySoundSettings.shared
    @State private var devices: [InputDevice] = InputDevice.all()

    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.S.xl) {
            SettingsGroup("Display") {
                SettingsRow("Advanced Mode") {
                    Toggle("", isOn: $display.advanced).labelsHidden().toggleStyle(PaletteToggleStyle())
                }
                .helpTip(HelpText.advanced)
                SettingsRow("High Contrast Readout") {
                    Toggle("", isOn: $display.highContrast).labelsHidden().toggleStyle(PaletteToggleStyle())
                }
                .helpTip(HelpText.settingsHighContrast)
            }
            KeyPlayerGroup(settings: keySound, catalog: .system)
            SettingsGroup("Listen") {
                SettingsRow("Listen to") {
                    SettingsMenu(current: LiveSettings.name(of: live.source, devices: devices)) {
                        Picker("", selection: deviceBinding) {
                            if LiveSource.systemAvailable { Text("System Audio").tag("system") }
                            Text("Default Input").tag("default")
                            ForEach(devices) { d in Text(d.name).tag("uid:\(d.uid)") }
                            if case .input(let uid?, _) = live.source, savedDeviceMissing {
                                Text(LiveSettings.name(of: live.source, devices: devices)).tag("uid:\(uid)")
                            }
                            if case .app(let id) = live.source {
                                Text(LiveSettings.name(of: live.source, devices: [])).tag("app:\(id)")
                            }
                        }
                    }
                }
                .helpTip(HelpText.settingsListenTo)
                if case .input(let uid, _) = live.source, !savedDeviceMissing {
                    let count = uid.flatMap { u in devices.first { $0.uid == u }?.channels } ?? 2
                    if count > 1 {
                        SettingsRow("Channel") {
                            SettingsMenu(current: channelBinding.wrappedValue == 0 ? "All channels" : "Channel \(channelBinding.wrappedValue)") {
                                Picker("", selection: channelBinding) {
                                    Text("All channels").tag(0)
                                    ForEach(1...count, id: \.self) { Text("Channel \($0)").tag($0) }
                                }
                            }
                        }
                        .helpTip(HelpText.settingsChannel)
                    }
                }
                SettingsRow("Start over after") {
                    SettingsMenu(current: "\(Int(live.gap)) s of silence") {
                        Picker("", selection: $live.gap) {
                            ForEach(LiveSettings.gaps, id: \.self) { Text("\(Int($0)) s of silence").tag($0) }
                        }
                    }
                }
                .helpTip(HelpText.settingsStartOver)
                SettingsRow("Song names from Spotify & browsers") {
                    Toggle("", isOn: $live.songNames).labelsHidden().toggleStyle(PaletteToggleStyle())
                }
                .helpTip(HelpText.settingsSongNames)
            }
            .onAppear {
                devices = InputDevice.all()
                logFallback()
            }
            SettingsGroup("Download") {
                SettingsRow("Format") {
                    SettingsMenu(current: downloadFormat.format.menuTitle) {
                        Picker("", selection: Binding(
                            get: { downloadFormat.format }, set: { downloadFormat.set($0, from: "Settings") })) {
                            ForEach(DownloadFormat.allCases, id: \.self) { Text($0.menuTitle).tag($0) }
                        }
                    }
                }
                .helpTip(HelpText.settingsDownloadFormat)
                SettingsRow("DL LINKS text file") {
                    Toggle("", isOn: Binding(get: { linksLog.writesFile }, set: { linksLog.set($0) }))
                        .labelsHidden().toggleStyle(PaletteToggleStyle())
                }
                .helpTip(HelpText.settingsLinksFile)
            }
            SettingsGroup("File names") {
                SettingsRow("Add key + BPM") {
                    SettingsMenu(current: Self.title(of: rename.choice)) {
                        Picker("", selection: Binding(
                            get: { rename.choice }, set: { rename.set($0, from: "Settings") })) {
                            Text("Ask me each time").tag(RenameChoice.ask)
                            Text("Always").tag(RenameChoice.always)
                            Text("Never").tag(RenameChoice.never)
                        }
                    }
                }
                .helpTip(HelpText.settingsRename)
            }
            SettingsGroup("General") {
                SettingsRow("Open at Login") {
                    Toggle("", isOn: Binding(get: { loginItem.enabled }, set: { loginItem.set($0) }))
                        .labelsHidden().toggleStyle(PaletteToggleStyle())
                }
                .helpTip(HelpText.settingsOpenAtLogin)
                if let m = loginItem.message {
                    HStack(spacing: Theme.S.s) {
                        Text(m).font(Theme.T.note).foregroundColor(palette.a2).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        if loginItem.canOpenSystemSettings {
                            SettingsButton("Open System Settings") { loginItem.openSystemSettings() }
                        }
                    }
                    .padding(.horizontal, Theme.S.m).padding(.vertical, Theme.S.s)
                }
            }
            .onAppear { loginItem.refresh() }
            SettingsGroup("Shortcuts") {
                SettingsRow("Quick Keys") {
                    SettingsButton("Open (\(QuickKeys.tipDisplay(QuickKeys.quickKeysID)))") { QuickKeys.openFromElsewhere() }
                }
                .helpTip(HelpText.settingsShortcuts)
            }
        }
        .padding(Theme.S.xl)
        .frame(width: 460)
        .background(Plate.backdrop.color)
        .environment(\.colorScheme, .dark)
        .tint(palette.a1)
        .environment(\.helpMode, help.isOn)
        .helpTipLayer()
    }

    private static func title(of choice: RenameChoice) -> String {
        switch choice {
        case .ask: return "Ask me each time"
        case .always: return "Always"
        case .never: return "Never"
        }
    }

    /// The saved device isn't in the list (unplugged, renamed, lookup failed): Listen refuses it
    /// (LiveSourcePlan), and the popup shows it as "Missing Input", never blank and never as another
    /// source. The saved choice stays until J picks something.
    private var savedDeviceMissing: Bool {
        if case .input(let uid?, _) = live.source { return !devices.contains { $0.uid == uid } }
        return false
    }

    private func logFallback() {
        if savedDeviceMissing {
            AppLog.log("settings: saved listen device not found (\(devices.count) inputs listed); popup shows Missing Input")
        }
    }

    /// "system" | "default" | "uid:<device uid>" | "app:<id>"; a new device starts on all channels.
    private var deviceBinding: Binding<String> {
        Binding(get: {
            switch live.source {
            case .system: return "system"
            case .input(nil, _): return "default"
            case .input(let uid?, _): return "uid:\(uid)"
            case .app(let id): return "app:\(id)"
            }
        }, set: { tag in
            if tag.hasPrefix("app:") { return }   // the current app choice re-selected: nothing to change
            if tag == "system" { live.source = .system }
            else if tag == "default" { live.source = .input(uid: nil, channel: 0) }
            else { live.source = .input(uid: String(tag.dropFirst(4)), channel: 0) }
        })
    }

    private var channelBinding: Binding<Int> {
        Binding(get: {
            if case .input(_, let ch) = live.source { return ch }
            return 0
        }, set: { ch in
            if case .input(let uid, _) = live.source { live.source = .input(uid: uid, channel: ch) }
        })
    }
}

/// How the window looks, remembered between launches: High Contrast Readout (Settings and the
/// View menu; the one owner: each surface's root puts it in the environment as `\.palette`,
/// View.paletteRoot), Advanced Mode (View › Advanced Mode ⌥⌘A and Settings) and Advanced mode's own choices (chord quality, voicing, length, the MATCH TO
/// key). Views that observe this object redraw when any of them changes.
final class DisplaySettings: ObservableObject {
    static let shared = DisplaySettings()
    static let key = "highContrast"
    /// The window's Advanced mode (the menu-bar pocket has none since option C, J 2026-11-22).
    static let advancedKey = "advancedMode"
    static let matchKeyKey = "matchToKey"
    static let qualityKey = "chordQuality"
    static let voicingKey = "chordVoicing"
    static let barsKey = "chordBars"
    private let defaults: UserDefaults

    @Published var highContrast: Bool {
        didSet {
            defaults.set(highContrast, forKey: DisplaySettings.key)
        }
    }

    /// The window's Advanced mode: the window grows a harmony column (Camelot, chords, MATCH TO,
    /// the key wheel, notes heard). Off = the default, minimal window. Its footer box, View ›
    /// Advanced Mode (⌥⌘A) and Settings › Display all set this one.
    @Published var advanced: Bool {
        didSet {
            guard advanced != oldValue else { return }
            defaults.set(advanced, forKey: DisplaySettings.advancedKey)
            AppLog.log("advanced mode (window) \(advanced ? "on" : "off")")
        }
    }

    /// The project's key MATCH TO compares against ("Eb", "F#m"); nil = none picked.
    @Published var matchKey: String? {
        didSet {
            if let k = matchKey { defaults.set(k, forKey: DisplaySettings.matchKeyKey) }
            else { defaults.removeObject(forKey: DisplaySettings.matchKeyKey) }
        }
    }

    @Published var chordQuality: ChordQuality {
        didSet { defaults.set(chordQuality.rawValue, forKey: DisplaySettings.qualityKey) }
    }

    @Published var chordVoicing: Voicing {
        didSet { defaults.set(chordVoicing.rawValue, forKey: DisplaySettings.voicingKey) }
    }

    /// 1, 2 or 4 bars (ChordClip.barChoices).
    @Published var chordBars: Int {
        didSet {
            if !ChordClip.barChoices.contains(chordBars) { chordBars = 1; return }
            defaults.set(chordBars, forKey: DisplaySettings.barsKey)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        highContrast = defaults.bool(forKey: DisplaySettings.key)
        advanced = defaults.bool(forKey: DisplaySettings.advancedKey)
        matchKey = defaults.string(forKey: DisplaySettings.matchKeyKey).flatMap { KeyNames.parse($0) == nil ? nil : $0 }
        chordQuality = defaults.string(forKey: DisplaySettings.qualityKey).flatMap(ChordQuality.init(rawValue:)) ?? .triad
        chordVoicing = defaults.string(forKey: DisplaySettings.voicingKey).flatMap(Voicing.init(rawValue:)) ?? .root
        let bars = defaults.integer(forKey: DisplaySettings.barsKey)
        chordBars = ChordClip.barChoices.contains(bars) ? bars : 1
    }
}

/// Opens the Settings window from outside the app menu (the menu-bar item). The SwiftUI
/// selectors changed name between macOS releases, so the app menu's own ⌘, item is clicked.
enum SettingsOpener {
    static func open() {
        NSApp.activate(ignoringOtherApps: true)
        guard let appMenu = NSApp.mainMenu?.items.first?.submenu,
              let i = appMenu.items.firstIndex(where: { $0.keyEquivalent == "," && $0.keyEquivalentModifierMask == .command })
        else { NSSound.beep(); return }
        appMenu.performActionForItem(at: i)
    }
}

struct SettingsGroup<Content: View>: View {
    @Environment(\.palette) private var palette
    let title: String
    let content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Theme.S.s) {
            Text(title.uppercased()).captionStyle().foregroundColor(palette.a2)
                .padding(.horizontal, Theme.S.xs)
            VStack(spacing: 0) { content }
                .background(RoundedRectangle(cornerRadius: Theme.R.well).fill(Theme.black.opacity(0.35)))
                .overlay(RoundedRectangle(cornerRadius: Theme.R.well).stroke(palette.a4, lineWidth: 1))
        }
    }
}

struct SettingsRow<Trailing: View>: View {
    @Environment(\.palette) private var palette
    let title: String
    let trailing: Trailing

    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: Theme.S.m) {
            Text(title).font(Theme.T.body).foregroundColor(Theme.textHi)
            Spacer(minLength: Theme.S.m)
            trailing
        }
        .padding(.horizontal, Theme.S.m)
        .frame(minHeight: Theme.H.lg + Theme.S.s)
        .overlay(alignment: .bottom) { Rectangle().fill(palette.a5).frame(height: 1) }
    }
}

struct SettingsMenu<Items: View>: View {
    @Environment(\.palette) private var palette
    let current: String
    let alarm: Bool
    let items: Items

    init(current: String, alarm: Bool = false, @ViewBuilder items: () -> Items) {
        self.current = current
        self.alarm = alarm
        self.items = items()
    }

    var body: some View {
        Menu {
            items
        } label: {
            HStack(spacing: Theme.S.xs) {
                Text(current).font(Theme.T.value).foregroundColor(alarm ? Theme.redText : palette.a1).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundColor(palette.a2)
            }
        }
        .menuStyle(BorderlessButtonMenuStyle(showsMenuIndicator: false))
        .fixedSize()
    }
}

struct SettingsButton: View {
    @Environment(\.palette) private var palette
    let title: String
    let action: () -> Void

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(Theme.T.value).foregroundColor(palette.a1)
                .padding(.horizontal, Theme.S.m).frame(height: Theme.H.sm + Theme.S.xs)
                .background(RoundedRectangle(cornerRadius: Theme.R.key).fill(palette.a5))
                .overlay(RoundedRectangle(cornerRadius: Theme.R.key).stroke(palette.a4, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

struct PaletteToggleStyle: ToggleStyle {
    @Environment(\.palette) private var palette

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule().fill(configuration.isOn ? palette.a1 : Theme.black.opacity(0.5))
                    .overlay(Capsule().stroke(configuration.isOn ? palette.a1 : palette.a4, lineWidth: 1))
                Circle().fill(configuration.isOn ? palette.ink : palette.a3).padding(3)
            }
            .frame(width: 40, height: 22)
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "on" : "off")
    }
}
