import Foundation

enum MacAudio: CaseIterable, Equatable {
    case tap
    case screen

    static func pick(_ os: OperatingSystemVersion) -> MacAudio? {
        let v = (os.majorVersion, os.minorVersion)
        if v >= (14, 2) { return .tap }
        return v >= (13, 0) ? .screen : nil
    }

    static let current = pick(ProcessInfo.processInfo.operatingSystemVersion)

    var permission: PermissionKind {
        switch self {
        case .tap: return .audioCapture
        case .screen: return .screen
        }
    }

    var permissionText: String {
        "ALLOW \(Brand.wordmark) IN SYSTEM SETTINGS › PRIVACY & SECURITY › \(permission.title.uppercased())"
    }

    func capture(app: String?) -> AudioCapture? {
        switch self {
        case .tap:
            return MacAudio.tapHardware.map { TapCapture(app: app, hardware: $0) }
        case .screen:
            if #available(macOS 13.0, *) { return SystemAudioCapture(appBundleID: app) }
            return nil
        }
    }

    static let tapHardware: TapHardware? = {
        if #available(macOS 14.2, *) { return CoreAudioTaps() }
        return nil
    }()
}
