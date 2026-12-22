import AppKit

enum ChordSend {
    static func post(_ message: PluginChord.Message, token: UInt64, env: AppHandoff.Env = .live) {
        guard !env.sandboxed(), env.appRunning() else {
            FaceLog.line(token, "chord \(message.move.rawValue): \(env.sandboxed() ? "sandboxed host" : "the Beat Key app is not open"), so MIDI only")
            return
        }
        env.post(PluginChord.name, message.userInfo)
    }
}
