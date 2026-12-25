import Foundation

final class DownloadFormatSettings: ObservableObject {
    static let key = "downloadFormat"
    static let shared = DownloadFormatSettings()
    private let defaults: UserDefaults

    @Published private(set) var format: DownloadFormat

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        format = DownloadFormatSettings.saved(defaults: defaults)
    }

    static func saved(defaults: UserDefaults = .standard) -> DownloadFormat {
        defaults.string(forKey: key).flatMap(DownloadFormat.init(rawValue:)) ?? .standard
    }

    func set(_ new: DownloadFormat, from source: String) {
        guard new != format else { return }
        AppLog.log("download format: \(format.rawValue) -> \(new.rawValue) (\(source))")
        format = new
        defaults.set(new.rawValue, forKey: DownloadFormatSettings.key)
    }
}

final class LinksLogSettings: ObservableObject {
    static let key = "writeLinksFile"
    static let shared = LinksLogSettings()
    private let defaults: UserDefaults

    @Published private(set) var writesFile: Bool

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        writesFile = LinksLogSettings.saved(defaults: defaults)
    }

    static func saved(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    func set(_ on: Bool) {
        guard on != writesFile else { return }
        AppLog.log("DL LINKS file \(on ? "on" : "off")")
        writesFile = on
        defaults.set(on, forKey: LinksLogSettings.key)
    }
}
