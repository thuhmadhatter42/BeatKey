import Foundation

enum DownloadFormat: String, CaseIterable, Equatable {
    case mp3, wav, m4a, aiff

    static let standard = DownloadFormat.mp3

    var ext: String { rawValue }
    var title: String { rawValue.uppercased() }

    var menuTitle: String {
        switch self {
        case .mp3: return "MP3 · small, plays everywhere"
        case .wav: return "WAV · lossless, large"
        case .m4a: return "M4A · plays in Messages"
        case .aiff: return "AIFF · lossless, large"
        }
    }

    var spoken: String {
        switch self {
        case .mp3: return "MP3"
        case .wav: return "WAV"
        case .m4a: return "M4A"
        case .aiff: return "AIFF"
        }
    }

    var carriesCover: Bool { self != .wav }
    var hasBpmKeyFrames: Bool { self == .mp3 || self == .aiff }
}
