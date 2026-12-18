import Foundation

struct KeySound: Hashable {
    enum Source: Hashable {
        case gm(program: UInt8, bankLSB: UInt8, bankName: String)
    }

    let id: String
    let title: String
    let source: Source

    static let piano = KeySound(id: "piano", title: "Piano", source: .gm(program: 0, bankLSB: 0, bankName: "Piano 1"))
    static let rhodes = KeySound(id: "rhodes", title: "Rhodes", source: .gm(program: 4, bankLSB: 24, bankName: "60's E.Piano"))
    static let electricPianoAlt = KeySound(id: "electricPianoAlt", title: "Electric Piano Alt", source: .gm(program: 5, bankLSB: 0, bankName: "E.Piano 2"))

    static let builtIn: [KeySound] = [piano, rhodes, electricPianoAlt]

    static func named(_ id: String) -> KeySound? { builtIn.first { $0.id == id } }

    var detail: String {
        switch source {
        case .gm(let program, _, let bankName): return "program \(program), bank \(bankName)"
        }
    }
}

final class KeySoundSettings: ObservableObject {
    static let key = "keyPlayerSound"
    static let shared = KeySoundSettings()
    private let defaults: UserDefaults

    @Published private(set) var sound: KeySound

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        sound = KeySoundSettings.saved(defaults: defaults)
    }

    static func saved(defaults: UserDefaults = .standard) -> KeySound {
        defaults.string(forKey: key).flatMap(KeySound.named) ?? .piano
    }

    func set(_ new: KeySound, from source: String) {
        guard new != sound else { return }
        AppLog.log("key player sound: \(sound.id) -> \(new.id) (\(source))")
        sound = new
        defaults.set(new.id, forKey: KeySoundSettings.key)
    }
}
