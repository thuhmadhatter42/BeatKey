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

final class LiveLevel {
    static let tick: TimeInterval = 1.0 / 20
    static let fall: Float = 0.8
    private let lock = NSLock()
    private var loudest: Float = 0
    private(set) var value: Float = 0
    private var viewers: [ObjectIdentifier: (Float) -> Void] = [:]
    private var clock: Timer?

    var listening = false {
        didSet {
            guard listening != oldValue else { return }
            if !listening {
                lock.lock(); loudest = 0; lock.unlock()
                show(0)
            }
            run()
        }
    }

    var running: Bool { clock != nil }

    func hear(_ peak: Float) {
        lock.lock()
        loudest = max(loudest, peak)
        lock.unlock()
    }

    func step() {
        lock.lock()
        let pk = loudest
        loudest = 0
        lock.unlock()
        let next = max(LevelMeter.scale(pk), value * LiveLevel.fall)
        show(next < 0.01 ? 0 : next)
    }

    func watch(_ id: ObjectIdentifier, _ draw: @escaping (Float) -> Void) {
        viewers[id] = draw
        draw(value)
        run()
    }

    func unwatch(_ id: ObjectIdentifier) {
        viewers[id] = nil
        run()
    }

    private func show(_ v: Float) {
        guard v != value else { return }
        value = v
        viewers.values.forEach { $0(v) }
    }

    private func run() {
        let want = listening && !viewers.isEmpty
        if want && clock == nil {
            let t = Timer(timeInterval: LiveLevel.tick, repeats: true) { [weak self] _ in self?.step() }
            RunLoop.main.add(t, forMode: .common)
            clock = t
        } else if !want {
            clock?.invalidate()
            clock = nil
        }
    }
}
