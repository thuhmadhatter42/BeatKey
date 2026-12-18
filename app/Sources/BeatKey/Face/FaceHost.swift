import Foundation

enum FaceLogin {
    static var inApp = false
}

struct DoctorReport: Equatable {
    enum Outcome: Equatable { case ok, fixed, failed }
    let outcome: Outcome
    let title: String
    let line: String

    static let stages = ["doctor-ytdlp", "doctor-ffmpeg", "doctor-js", "doctor-analyzer", "doctor-downloads"]
    static let permissionHint = "Allow Downloads access in System Settings › Privacy & Security › Files and Folders"
}

enum FaceSurface: Equatable, CaseIterable {
    case bar
    case app
    case plugin
    case suite

    var inHost: Bool { self == .plugin || self == .suite }
    var showsFileControls: Bool { self == .app }
    var showsListen: Bool { !inHost }
    var showsSettings: Bool { !inHost }
    var showsMini: Bool { !inHost }
    var showsFormat: Bool { !inHost }
    var showsImportAudio: Bool { inHost }
}

struct LoginPrompt: Equatable {
    let url: String
    let reason: String
}

final class LiveLevel: ObservableObject {
    @Published var value: Float = 0
}
