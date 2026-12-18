import CoreAudio
import Foundation

enum TapChange: Equatable {
    case outputDevice
    case alive(Bool)
    case rate(Double)

    func needsRebuild(openedAt rate: Double) -> Bool {
        switch self {
        case .outputDevice: return true
        case .alive(let on): return !on
        case .rate(let now): return now != rate
        }
    }
}

final class TapCapture: AudioCapture {
    static let work = DispatchQueue(label: "com.jshriver.beatkey.tap")
    static let ledger = TapLedger { AppLog.log($0) }
    static let silenceCheck: TimeInterval = 5
    static let settle: TimeInterval = 0.3

    let appBundleID: String?
    var onDrop: ((CaptureDrop) -> Void)?
    private let hardware: TapHardware
    private let ledger: TapLedger
    private let permission: TapPermission
    private let work: DispatchQueue
    private let isOpen: (String) -> Bool
    private let processes: (String) -> [AudioObjectID]
    private let io = DispatchQueue(label: "com.jshriver.beatkey.tap-audio")
    private lazy var feed = MonoFeed(label: scopeLabel)
    private var onSamples: (([Float]) -> Void)?
    private var onError: ((String) -> Void)?
    private var quitWatch: AppQuitWatch?

    private let lock = NSLock()
    private var stoppedFlag = false
    private var heardFlag = false

    private var rig: TapRig?
    private var watches: [TapWatch] = []
    private var targets: [AudioObjectID] = []
    private var rebuildWaiting = false
    private var dropped = false

    init(app: String?, hardware: TapHardware, ledger: TapLedger = TapCapture.ledger, permission: TapPermission = .shared,
         work: DispatchQueue = TapCapture.work,
         isOpen: @escaping (String) -> Bool = { AudioApps.runningBundleIDs().contains($0) },
         processes: @escaping (String) -> [AudioObjectID] = { AudioApps.objects(of: $0) }) {
        appBundleID = app
        self.hardware = hardware
        self.ledger = ledger
        self.permission = permission
        self.work = work
        self.isOpen = isOpen
        self.processes = processes
    }

    private var scopeLabel: String { appBundleID.map { "app \($0)" } ?? "all apps" }

    private var stopped: Bool {
        get { lock.lock(); defer { lock.unlock() }; return stoppedFlag }
        set { lock.lock(); stoppedFlag = newValue; lock.unlock() }
    }

    private var heard: Bool {
        get { lock.lock(); defer { lock.unlock() }; return heardFlag }
        set { lock.lock(); heardFlag = newValue; lock.unlock() }
    }

    func start(onSamples: @escaping ([Float]) -> Void, onError: @escaping (String) -> Void) {
        self.onSamples = onSamples
        self.onError = onError
        quitWatch = appBundleID.map { id in AppQuitWatch(id) { [weak self] in self?.appQuit() } }
        work.async { self.begin() }
    }

    func stop() {
        stopped = true
        quitWatch = nil
        work.async { self.closeRig() }
    }

    func appQuit() {
        work.async { [weak self] in self?.reportGone("app quit") }
    }

    private func reportGone(_ why: String) {
        guard !stopped, !dropped else { return }
        dropped = true
        AppLog.log("system audio: \(scopeLabel) is gone (\(why)); telling Listen")
        onDrop?(.gone(why: why))
    }

    private func begin() {
        guard !stopped else { return }
        ledger.sweepOnce(hardware)
        if let id = appBundleID, !isOpen(id) { reportGone("not open"); return }
        do { try openRig() }
        catch let f as TapFault { refuse(f) }
        catch { refuse(TapFault(step: "open the tap", reason: .notFound)) }
    }

    static func scope(app: [AudioObjectID]?, own: AudioObjectID?) throws -> TapScope {
        if let ids = app { return .only(ids) }
        guard let me = own else { throw TapFault(step: "find Beat Key's own audio process", reason: .notFound) }
        return .everyone(except: [me])
    }

    private func openRig() throws {
        let ids = appBundleID.map(processes)
        let own = try TapRig.step("find Beat Key's own audio process") { try hardware.ownProcess() }
        let scope = try TapCapture.scope(app: ids, own: own)
        targets = ids ?? []
        if permission.state != .granted {
            AppLog.log("permissions: system audio recording \(PermissionGuideModel.word(permission.state)); "
                       + "starting the tap, macOS asks on its first start (Listen on Mac audio)")
        }
        let r = try TapRig(scope, hardware: hardware, ledger: ledger, queue: io) { [weak self] list, rate in
            self?.hear(list, rate: rate)
        }
        rig = r
        permission.record(granted: true)
        try watch(r)
        AppLog.log("system audio: tapping \(scopeLabel) at \(Int(r.rate)) Hz"
                   + (ids.map { " (\($0.count) audio process\($0.count == 1 ? "" : "es"))" } ?? ""))
        checkSilence(r)
    }

    private func closeRig() {
        watches.forEach { $0.cancel() }
        watches = []
        rig?.close().forEach { AppLog.log($0.logLine) }
        rig = nil
    }

    private func hear(_ list: UnsafeMutableAudioBufferListPointer, rate: Double) {
        guard !stopped else { return }
        let samples = feed.process(list, rate: rate)
        guard !samples.isEmpty else { return }
        if !heard, samples.contains(where: { $0 != 0 }) { heard = true }
        onSamples?(samples)
    }

    private func watch(_ r: TapRig) throws {
        func on(_ news: TapNews, _ react: @escaping (TapCapture) throws -> Void) throws {
            watches.append(try TapRig.step("watch \(news)") {
                try hardware.watch(news, tap: r.tap, aggregate: r.aggregate, queue: work) { [weak self, weak r] in
                    guard let self = self, let r = r, r === self.rig, !self.stopped else { return }
                    do { try react(self) }
                    catch let f as HALFault { AppLog.log(TapFault(step: "read \(news)", reason: .status(f.status)).logLine) }
                    catch { AppLog.log("ERROR read \(news): \(error)") }
                }
            })
        }
        let hw = hardware, tap = r.tap, aggregate = r.aggregate
        try on(.outputDevice) { $0.changed(.outputDevice) }
        try on(.aggregateAlive) { $0.changed(.alive(try hw.isAlive(aggregate))) }
        try on(.aggregateRate) { $0.changed(.rate(try hw.aggregateRate(aggregate))) }
        try on(.tapFormat) { $0.changed(.rate(try hw.tapRate(tap))) }
        if appBundleID != nil { try on(.processList) { $0.retarget() } }
    }

    private func changed(_ change: TapChange) {
        guard let r = rig, change.needsRebuild(openedAt: r.rate), !rebuildWaiting else { return }
        rebuildWaiting = true
        AppLog.log("system audio: \(change) while tapping \(scopeLabel) at \(Int(r.rate)) Hz; opening the tap again")
        work.asyncAfter(deadline: .now() + TapCapture.settle) { [weak self] in
            guard let self = self else { return }
            self.rebuildWaiting = false
            self.rebuild(attempt: 1)
        }
    }

    private func rebuild(attempt: Int) {
        guard !stopped, !dropped else { return }
        closeRig()
        do { try openRig() }
        catch let f as TapFault {
            closeRig()
            guard !f.isPermission, case .retry(let after) = InputRecovery.next(attempt: attempt, ok: false) else { refuse(f); return }
            AppLog.log("\(f.logLine); trying once more in \(after) s")
            onDrop?(.waiting)
            work.asyncAfter(deadline: .now() + after) { [weak self] in self?.rebuild(attempt: attempt + 1) }
        }
        catch { refuse(TapFault(step: "open the tap again", reason: .notFound)) }
    }

    private func retarget() {
        guard let id = appBundleID, let r = rig else { return }
        let now = processes(id)
        guard now != targets else { return }
        do {
            try r.retarget(now)
            AppLog.log("system audio: \(scopeLabel) now has \(now.count) audio process\(now.count == 1 ? "" : "es"); tap updated")
            targets = now
        } catch let f as TapFault {
            AppLog.log(f.logLine)
            rebuild(attempt: 1)
        } catch { AppLog.log("ERROR change the tapped processes: \(error)") }
    }

    private func checkSilence(_ r: TapRig) {
        work.asyncAfter(deadline: .now() + TapCapture.silenceCheck) { [weak self, weak r] in
            guard let self = self, let r = r, r === self.rig, !self.stopped, !self.heard else { return }
            do {
                try r.checkPermission()
                self.checkSilence(r)
            } catch let f as TapFault {
                self.refuse(f)
            } catch { AppLog.log("ERROR check system audio permission: \(error)") }
        }
    }

    private func refuse(_ f: TapFault) {
        closeRig()
        guard !stopped else { return }
        AppLog.log("\(f.logLine) (\(scopeLabel))")
        if f.isPermission {
            AppLog.log("permissions: macOS refused system audio recording; opening the permission guide")
            permission.record(granted: false)
            PermissionGuide.shared.need(.audioCapture, why: "Listen on Mac audio")
        }
        onError?(TapCapture.text(f))
    }

    static func text(_ f: TapFault) -> String {
        if f.isPermission { return MacAudio.tap.permissionText }
        switch f.reason {
        case .promptTimedOut: return "THE MACOS PERMISSION POP-UP TIMED OUT · QUIT AND REOPEN BEAT KEY"
        case .status, .notFound: return "COULDN'T HEAR THE MAC'S AUDIO · USE REPORT TO SEND US THE LOG"
        }
    }
}
