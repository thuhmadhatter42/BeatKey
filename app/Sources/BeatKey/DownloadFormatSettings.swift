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
