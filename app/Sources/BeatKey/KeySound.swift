import AudioToolbox
import Foundation

struct AUInstrument: Hashable, Codable {
    let type: UInt32
    let subType: UInt32
    let manufacturer: UInt32
    let name: String
    let maker: String

    var componentDescription: AudioComponentDescription {
        AudioComponentDescription(componentType: type, componentSubType: subType, componentManufacturer: manufacturer,
                                  componentFlags: 0, componentFlagsMask: 0)
    }

    var id: String { "au:" + [type, subType, manufacturer].map { String(format: "%08x", $0) }.joined(separator: "-") }

    var fullName: String { "\(name) by \(maker)" }
}

struct KeySound: Hashable {
    enum Source: Hashable {
        case gm(program: UInt8, bankLSB: UInt8, bankName: String)
        case audioUnit(AUInstrument)
    }

    let id: String
    let title: String
    let source: Source

    static let piano = KeySound(id: "piano", title: "Piano", source: .gm(program: 0, bankLSB: 0, bankName: "Piano 1"))
    static let rhodes = KeySound(id: "rhodes", title: "Rhodes", source: .gm(program: 4, bankLSB: 24, bankName: "60's E.Piano"))
    static let electricPianoAlt = KeySound(id: "electricPianoAlt", title: "Electric Piano Alt", source: .gm(program: 5, bankLSB: 0, bankName: "E.Piano 2"))

    static let builtIn: [KeySound] = [piano, rhodes, electricPianoAlt]

    static func named(_ id: String) -> KeySound? { builtIn.first { $0.id == id } }

    static func instrument(_ i: AUInstrument) -> KeySound { KeySound(id: i.id, title: i.name, source: .audioUnit(i)) }

    var instrument: AUInstrument? {
        if case .audioUnit(let i) = source { return i }
        return nil
    }

    var detail: String {
        switch source {
        case .gm(let program, _, let bankName): return "program \(program), bank \(bankName)"
        case .audioUnit(let i): return "Audio Unit \(i.fullName)"
        }
    }
}

enum KeySoundProblem: Equatable {
    case missing(AUInstrument)
    case wontLoad(AUInstrument, reason: String)
    case noEditor(AUInstrument)

    var silent: Bool {
        if case .noEditor = self { return false }
        return true
    }

    var rowValue: String? {
        switch self {
        case .missing(let i): return "\(i.name) (missing)"
        case .wontLoad(let i, _): return "\(i.name) (won't load)"
        case .noEditor: return nil
        }
    }

    var message: String {
        switch self {
        case .missing(let i): return "\(i.fullName) is not installed. The key player is silent until you pick another sound."
        case .wontLoad(let i, let reason): return "\(i.fullName) would not load (\(reason)). The key player is silent until you pick another sound."
        case .noEditor(let i): return "\(i.fullName) has no editor of its own."
        }
    }

    var lcd: String? {
        switch self {
        case .missing(let i): return "KEY PLAYER SILENT · \(i.name) MISSING"
        case .wontLoad(let i, _): return "KEY PLAYER SILENT · \(i.name) WON'T LOAD"
        case .noEditor: return nil
        }
    }
}

final class KeySoundSettings: ObservableObject {
    static let key = "keyPlayerSound"
    static let instrumentKey = "keyPlayerInstrument"
    static let statesKey = "keyPlayerInstrumentStates"
    static let shared = KeySoundSettings()
    private let defaults: UserDefaults

    @Published private(set) var sound: KeySound
    @Published private(set) var problem: KeySoundProblem?

    init(defaults: UserDefaults = .standard, catalog: InstrumentCatalog = .system) {
        self.defaults = defaults
        sound = KeySoundSettings.saved(defaults: defaults)
        if let i = sound.instrument, !catalog.isInstalled(i) { report(.missing(i)) }
    }

    static func saved(defaults: UserDefaults = .standard) -> KeySound {
        guard let id = defaults.string(forKey: key) else { return .piano }
        if let s = KeySound.named(id) { return s }
        guard id.hasPrefix("au:") else { return .piano }
        guard let data = defaults.data(forKey: instrumentKey),
              let i = try? JSONDecoder().decode(AUInstrument.self, from: data), i.id == id else {
            AppLog.log("ERROR key player: saved instrument \(id) has no readable name; shown as Unknown instrument")
            return .instrument(unknown(id))
        }
        return .instrument(i)
    }

    private static func unknown(_ id: String) -> AUInstrument {
        let c = id.dropFirst(3).split(separator: "-").map { UInt32($0, radix: 16) ?? 0 } + [0, 0, 0]
        return AUInstrument(type: c[0], subType: c[1], manufacturer: c[2], name: "Unknown instrument", maker: "an unknown maker")
    }

    func set(_ new: KeySound, from source: String) {
        guard new != sound || problem?.silent == true else { return }
        AppLog.log("key player sound: \(sound.id) -> \(new.id), \(new.detail) (\(source))")
        sound = new
        problem = nil
        defaults.set(new.id, forKey: KeySoundSettings.key)
        if let i = new.instrument, let data = try? JSONEncoder().encode(i) {
            defaults.set(data, forKey: KeySoundSettings.instrumentKey)
        }
    }

    func report(_ p: KeySoundProblem?) {
        guard p != problem else { return }
        problem = p
        if let p { AppLog.log("ERROR key player: \(p.message)") }
    }

    func state(for i: AUInstrument) -> [String: Any]? {
        guard let blob = (defaults.dictionary(forKey: KeySoundSettings.statesKey) as? [String: Data])?[i.id] else { return nil }
        do {
            return try PropertyListSerialization.propertyList(from: blob, format: nil) as? [String: Any]
        } catch {
            AppLog.log("ERROR key player: the saved sound of \(i.fullName) is unreadable (\(error.localizedDescription)); it opens on its own default")
            return nil
        }
    }

    func keep(_ state: [String: Any], for i: AUInstrument) {
        do {
            let blob = try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0)
            var all = (defaults.dictionary(forKey: KeySoundSettings.statesKey) as? [String: Data]) ?? [:]
            guard all[i.id] != blob else { return }
            all[i.id] = blob
            defaults.set(all, forKey: KeySoundSettings.statesKey)
            AppLog.log("key player: kept the sound of \(i.fullName) (\(blob.count) bytes)")
        } catch {
            AppLog.log("ERROR key player: the sound of \(i.fullName) could not be saved (\(error.localizedDescription))")
        }
    }
}
