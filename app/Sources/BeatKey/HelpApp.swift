import AppKit
import SwiftUI

// The app's half of Help (the face's tips are Face/Help.swift): help mode's saved switch, the tips for
// the app's own windows (Settings, the permissions guide, Doctor, shortcuts) and the help window's table.

/// Help mode on / off, remembered between launches (UserDefaults `helpMode`, default off).
final class HelpSettings: ObservableObject {
    static let key = "helpMode"
    static let shared = HelpSettings()
    private let defaults: UserDefaults

    @Published var isOn: Bool {
        didSet {
            guard isOn != oldValue else { return }
            defaults.set(isOn, forKey: HelpSettings.key)
            AppLog.log("help mode \(isOn ? "on" : "off")")
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let v = defaults.object(forKey: HelpSettings.key), !(v is Bool) && !(v is NSNumber) {
            AppLog.log("help mode: stored value is not a switch; starting off")
            defaults.removeObject(forKey: HelpSettings.key)
        }
        isOn = defaults.bool(forKey: HelpSettings.key)
    }

    /// The HELP chip (window or pocket) or the View menu.
    func toggle(from place: String) {
        AppLog.log("help mode toggled from \(place)")
        isOn.toggle()
    }
}

extension HelpText {
    /// A Quick Keys row's shortcut for a tip, "" when the row has none (so the tip shows words alone).
    static func keys(_ id: String) -> String {
        let d = QuickKeys.tipDisplay(id)
        return d == "no shortcut" ? "" : d
    }

    static func chordsBody() -> String { "Click to hear and copy. Drag into a track or MIDI editor." }
    static func chordTip(_ name: String) -> String {
        "\(name): click to hear and copy it. Drag it into a track or MIDI editor."
    }
    static func chordHint() -> String {
        "Plays the chord and copies it as MIDI. Drag it into a track or MIDI editor"
    }
    static func keyboardBody() -> String { "Click a key or play A W S E D F T G Y H U J K. Z X: octave." }
    static func recentBody() -> String { "Past readings. Pick one to bring it back." }

    // Settings (the Settings window)
    static let settingsHighContrast = HelpTip(title: "HIGH CONTRAST", body: "Brighter text, no glow.")
    static let settingsKeySound = HelpTip(title: "KEY PLAYER SOUND", body: "Keyboard, chords and Mini: built-in or any AU instrument.")
    static let settingsListenTo = HelpTip(title: "LISTEN TO", body: "Where LISTEN hears from: System Audio, an input or an app.")
    static let settingsChannel = HelpTip(title: "CHANNEL", body: "Interface channel to read, or all.")
    static let settingsStartOver = HelpTip(title: "START OVER AFTER", body: "Silence length that ends a song.")
    static let settingsSongNames = HelpTip(title: "SONG NAMES", body: "Title from Spotify or a YouTube tab. macOS asks per app.")
    static let settingsRename = HelpTip(title: "FILE NAMES", body: "Add key + BPM to names. Pro Tools session files: asks first.")
    static let settingsDownloadFormat = HelpTip(title: "DOWNLOAD FORMAT", body: "File type DOWNLOAD saves. Plug-in downloads follow it.")
    static let settingsLinksFile = HelpTip(title: "DL LINKS FILE", body: "Each download's link, added to a dated text file.")
    static let settingsOpenAtLogin = HelpTip(title: "OPEN AT LOGIN", body: "Start Beat Key at login.")
    static let settingsShortcuts = HelpTip(title: "SHORTCUTS", body: "Quick Keys: every shortcut. Click one, type new keys.")

    // Permissions guide
    static let permissionGuide = HelpTip(title: "SET UP PERMISSIONS", body: "Each Mac permission, on or off. Skip any you don't want.")
    static func permission(_ k: PermissionKind) -> HelpTip {
        let body: String
        switch k {
        case .audioCapture, .screen: body = "Hear Mac audio. Allow Beat Key in System Settings."
        case .microphone: body = "Hear a mic or interface. Allow Beat Key in System Settings."
        case .accessibility: body = "Type BPM/key in your DAW. Allow Beat Key in System Settings."
        case .songNames: body = "Optional. Names the song playing in Spotify or a browser."
        }
        return HelpTip(title: k.title.uppercased(), body: body)
    }

    // Doctor
    static let runDoctor = HelpTip(title: "RUN DOCTOR", body: "Check and repair downloader, ffmpeg, analyzer.")

    // Keys and shortcuts
    static let keysOctave = HelpTip(title: "OCTAVE · Z X", body: "Z octave down, X up. Link field empty.")
    static let keysMode = HelpTip(title: "MAJOR / MINOR · SPACE", body: "Space flips the keyboard major/minor.")
    static let keysPaging = HelpTip(title: "PAGE FILES · ← →", body: "Arrows page files. Link field empty.")
    static var keysAutoTune: HelpTip { HelpTip(title: "AUTO-TUNE SHORTCUT", body: withKeys("Send key to Auto-Tune", keys("sendAutoTune"))) }
    static var keysAdvanced: HelpTip { HelpTip(title: "ADVANCED SHORTCUT", body: "Advanced on/off (\(QuickKeys.tipDisplay("advancedMode")))") }
    static let keysHelp = HelpTip(title: "HELP WINDOW · ⌘?", body: "Help › Beat Key Help. Help Mode: hover tips.")

    /// The help window's contents, in order. THE one list: the window draws it, the launch check
    /// and the tests read it, and `all` is made from it, so a tip cannot be missing from the window.
    /// Computed, like every tip that names a Quick Keys chord: a rebind shows at once, no relaunch.
    static var sections: [HelpSection] { [
        HelpSection(title: "Window and pocket: the readout",
                    tips: [readout, bpm, tempoFactor, keyDial, confidence, topKeys, ruledOut, manual, manualReset, keyboard, scale,
                           tuning, camelot, fileLine, showInFinder, prevFile, nextFile, status]),
        HelpSection(title: "Window and pocket: getting audio in",
                    tips: [linkField, downloadFormat, download, login, openAudio, findKey, source, listen, hold, reset]),
        HelpSection(title: "Window and pocket: sending", tips: [sendDAW, autoTune, exportMidi]),
        HelpSection(title: "Plug-in only", tips: [importAudio, analyzeSelection]),
        HelpSection(title: "Menu bar pocket only", tips: [dropZone, openWindow]),
        HelpSection(title: "Footer", tips: [recent, settings, color, report, advanced, help]),
        HelpSection(title: "Advanced mode",
                    tips: [pitchToFit, keyWheel, notesHeard, chords, quality, voicing, bars, borrowed, matchTo, matchShift, mini]),
        HelpSection(title: "Beat Key Mini", tips: [miniPanel, miniSound]),
        HelpSection(title: "Settings",
                    tips: [settingsHighContrast, settingsKeySound, settingsListenTo, settingsChannel, settingsStartOver, settingsSongNames, settingsRename, settingsDownloadFormat, settingsLinksFile, settingsOpenAtLogin,
                           settingsShortcuts]),
        HelpSection(title: "Permissions guide",
                    tips: [permissionGuide] + PermissionKind.needed.map(permission)),
        HelpSection(title: "Doctor", tips: [runDoctor, doctorResult]),
        HelpSection(title: "Keys and shortcuts",
                    tips: [keysOctave, keysMode, keysPaging, keysAutoTune, keysAdvanced, keysHelp]),
    ] }

    static var all: [HelpTip] { sections.flatMap { $0.tips } }

    /// Lines that break the table's rules (empty, too long, a title used twice); logged at launch.
    static func problems(_ tips: [HelpTip] = all) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for t in tips {
            if t.title.isEmpty || t.body.trimmingCharacters(in: .whitespaces).isEmpty { out.append("empty: \(t.title)") }
            if t.body.count > HelpTip.maxBody { out.append("too long (\(t.body.count)): \(t.title)") }
            if !seen.insert(t.id).inserted { out.append("title used twice: \(t.title)") }
        }
        return out
    }

    static func checkAtLaunch() {
        for p in problems() { AppLog.log("help text: \(p)") }
    }
}
