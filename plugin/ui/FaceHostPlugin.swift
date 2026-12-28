import Foundation

// What the shared face (app/Sources/BeatKey/Face/, listed in Face/FaceHost.swift) needs from its side,
// the plug-in's way. The app has its own of each (AppLog.swift, AutoTuneSend.swift).

/// The face's log lines: plugin.log through the core's writer (FaceLog), under "plugin".
enum AppLog {
    static func log(_ line: String) { FaceLog.line(0, line) }
}

extension HelpText {
    static func keys(_ id: String) -> String { "" }

    static func chordsBody() -> String { "Click to copy MIDI. Drag into a track or MIDI editor." }
    static func chordTip(_ name: String) -> String {
        "\(name): click to copy it as MIDI. Drag it into a track or MIDI editor."
    }
    static func chordHint() -> String {
        "Copies the chord as MIDI. Drag it into a track or MIDI editor"
    }
    static func keyboardBody() -> String { "The key's notes, lit on the keys." }
    static func recentBody() -> String { "Downloaded files. Pick one to show it in the Finder." }
}

extension AutoTuneSend {
    /// A plug-in has no global shortcuts: the SEND TO AUTO-TUNE tip shows its words alone.
    static var shortcutDisplay: String { "" }
}
