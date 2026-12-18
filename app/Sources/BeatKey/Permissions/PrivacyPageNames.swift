import Foundation

final class PrivacyPageNames {
    static let tablePath = "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex/Contents/Resources/Localizable.loctable"
    static let system = PrivacyPageNames(table: PrivacyPageNames.load(), os: ProcessInfo.processInfo.operatingSystemVersion)

    enum Page: String, CaseIterable {
        case screen = "SCREEN_CAPTURE_HEADER"
        case audioOnly = "AUDIO_CAPTURE_HEADER"
        case microphone = "MICROPHONE"
        case accessibility = "ACCESSIBILITY"
        case automation = "AUTOMATION"
    }

    private let table: [String: String]?
    private let os: OperatingSystemVersion
    private let lock = NSLock()
    private var said = Set<Page>()

    init(table: [String: String]?, os: OperatingSystemVersion) {
        self.table = table
        self.os = os
    }

    static func load(path: String = tablePath, languages: [String] = Locale.preferredLanguages) -> [String: String]? {
        guard let all = NSDictionary(contentsOfFile: path) as? [String: Any] else { return nil }
        let pick = Bundle.preferredLocalizations(from: Array(all.keys), forPreferences: languages).first ?? "en"
        return ((all[pick] ?? all["en"]) as? [String: Any])?.compactMapValues { $0 as? String }
    }

    func fallback(_ p: Page) -> String {
        switch p {
        case .screen: return os.majorVersion >= 15 ? "Screen & System Audio Recording" : "Screen Recording"
        case .audioOnly: return "System Audio Recording Only"
        case .microphone: return "Microphone"
        case .accessibility: return "Accessibility"
        case .automation: return "Automation"
        }
    }

    func name(_ p: Page) -> String {
        if let s = table?[p.rawValue], !s.isEmpty { return s }
        let f = fallback(p)
        lock.lock(); let first = said.insert(p).inserted; lock.unlock()
        if first {
            AppLog.log("permissions: macOS \(os.majorVersion).\(os.minorVersion) gives no name for \(p.rawValue) "
                       + "(\(table == nil ? "no \(PrivacyPageNames.tablePath)" : "key missing")); using \"\(f)\"")
        }
        return f
    }
}
