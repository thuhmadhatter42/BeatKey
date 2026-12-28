import Foundation

final class TapPermission {
    static let key = "audioCapture.answer"
    static let recheckGap: TimeInterval = 3
    static let shared = TapPermission(hardware: MacAudio.tapHardware)

    private let hardware: TapHardware?
    private let defaults: UserDefaults
    private let ledger: () -> TapLedger
    private let work: () -> DispatchQueue
    private let now: () -> Date
    private let lock = NSLock()
    private var asking = false
    private var lastAsked = Date.distantPast

    init(hardware: TapHardware?, defaults: UserDefaults = .standard,
         ledger: @escaping @autoclosure () -> TapLedger = TapCapture.ledger,
         work: @escaping @autoclosure () -> DispatchQueue = TapCapture.work,
         now: @escaping () -> Date = Date.init) {
        self.hardware = hardware
        self.defaults = defaults
        self.ledger = ledger
        self.work = work
        self.now = now
    }

    var state: PermissionState {
        switch defaults.object(forKey: TapPermission.key) as? Bool {
        case true?: return .granted
        case false?: return .denied
        case nil: return .notDetermined
        }
    }

    func record(granted: Bool) {
        guard state != (granted ? .granted : .denied) else { return }
        defaults.set(granted, forKey: TapPermission.key)
        AppLog.log("permissions: system audio recording is \(granted ? "allowed" : "not allowed")")
        PermissionEvents.announce()
    }

    func recheck() {
        guard state == .denied else { return }
        ask(gap: TapPermission.recheckGap)
    }

    func ask() { ask(gap: 0) }

    var isAsking: Bool { lock.lock(); defer { lock.unlock() }; return asking }

    private func ask(gap: TimeInterval) {
        lock.lock(); defer { lock.unlock() }
        guard let hw = hardware else {
            AppLog.log("ERROR permissions: system audio recording asked on a macOS without Core Audio taps")
            return
        }
        guard !asking, now().timeIntervalSince(lastAsked) >= gap else { return }
        AppLog.log(gap == 0 ? "permissions: asking macOS for system audio recording (opening a tap; macOS asks on its first start)"
                            : "permissions: checking system audio recording again (opening a tap)")
        asking = true
        lastAsked = now()
        work().async { self.probe(hw) }
    }

    private func probe(_ hw: TapHardware) {
        do {
            let own = try TapRig.step("find Beat Key's own audio process") { try hw.ownProcess() }
            let rig = try TapRig(try TapCapture.scope(app: nil, own: own), hardware: hw, ledger: ledger(),
                                 queue: DispatchQueue(label: "com.jshriver.beatkey.tap-probe")) { _, _ in }
            rig.close().forEach { AppLog.log($0.logLine) }
            record(granted: true)
        } catch let f as TapFault {
            if !(f.isPermission && state == .denied) { AppLog.log("\(f.logLine) (asking for system audio recording)") }
            if f.isPermission { record(granted: false) }
        } catch {
            AppLog.log("ERROR ask for system audio recording: \(error)")
        }
        lock.lock(); asking = false; lock.unlock()
        if state == .notDetermined { PermissionEvents.announce() }
    }
}
