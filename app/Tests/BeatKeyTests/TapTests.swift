import CoreAudio
import XCTest
@testable import BeatKey

final class FakeTapHardware: TapHardware {
    final class Watch: TapWatch {
        var cancelled = false
        func cancel() { cancelled = true }
    }

    var calls: [String] = []
    var failures: [String: OSStatus] = [:]
    var own: AudioObjectID? = 7
    var tapFormatRate = 48000.0
    var deviceRate = 48000.0
    var alive = true
    var existing: [String] = []
    var scopes: [TapScope] = []
    var retargets: [[AudioObjectID]] = []
    var audio: ((UnsafeMutableAudioBufferListPointer) -> Void)?
    var reactions: [TapNews: () -> Void] = [:]
    var watches: [Watch] = []
    var onCreateProc: () -> Void = {}
    private var next: AudioObjectID = 100

    private func note(_ call: String) throws {
        calls.append(call)
        if let st = failures[call] { throw HALFault(status: st) }
    }

    func ownProcess() throws -> AudioObjectID? { own }
    func createTap(_ scope: TapScope, uuid: UUID) throws -> AudioObjectID {
        try note("createTap"); scopes.append(scope); next += 1; return next
    }
    func destroyTap(_ tap: AudioObjectID) throws { try note("destroyTap") }
    func createAggregate(_ record: TapRecord) throws -> AudioObjectID { try note("createAggregate"); next += 1; return next }
    func destroyAggregate(_ aggregate: AudioObjectID) throws { try note("destroyAggregate") }
    func tapRate(_ tap: AudioObjectID) throws -> Double { if let st = failures["tapRate"] { throw HALFault(status: st) }; return tapFormatRate }
    func aggregateRate(_ aggregate: AudioObjectID) throws -> Double { deviceRate }
    func setAggregateRate(_ rate: Double, _ aggregate: AudioObjectID) throws { try note("setRate"); deviceRate = rate }
    func isAlive(_ aggregate: AudioObjectID) throws -> Bool { alive }
    func createProc(_ aggregate: AudioObjectID, queue: DispatchQueue,
                    audio: @escaping (UnsafeMutableAudioBufferListPointer) -> Void) throws -> AudioDeviceIOProcID {
        onCreateProc()
        try note("createProc"); self.audio = audio
        return { _, _, _, _, _, _, _ in 0 }
    }
    func destroyProc(_ proc: @escaping AudioDeviceIOProcID, _ aggregate: AudioObjectID) throws { try note("destroyProc") }
    func start(_ aggregate: AudioObjectID, _ proc: @escaping AudioDeviceIOProcID) throws { try note("start") }
    func stop(_ aggregate: AudioObjectID, _ proc: @escaping AudioDeviceIOProcID) throws { try note("stop") }
    func touchDescription(_ tap: AudioObjectID) throws { try note("touch") }
    func retarget(_ tap: AudioObjectID, to processes: [AudioObjectID]) throws { try note("retarget"); retargets.append(processes) }
    func find(_ record: TapRecord) throws -> (aggregate: AudioObjectID?, tap: AudioObjectID?) {
        try note("find")
        return (existing.contains(record.aggregateUID) ? 50 : nil, existing.contains(record.tapUUID.uuidString) ? 51 : nil)
    }
    func watch(_ news: TapNews, tap: AudioObjectID, aggregate: AudioObjectID, queue: DispatchQueue,
               changed: @escaping () -> Void) throws -> TapWatch {
        reactions[news] = changed
        let w = Watch(); watches.append(w); return w
    }

    func play(_ value: Float, frames: Int = 4800) {
        var samples = [Float](repeating: value, count: frames * 2)
        let list = AudioBufferList.allocate(maximumBuffers: 1)
        defer { free(list.unsafeMutablePointer) }
        samples.withUnsafeMutableBytes { p in
            list[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(p.count), mData: p.baseAddress)
            audio?(list)
        }
    }
}

final class TapTests: XCTestCase {
    private var lines: [String] = []
    private let lock = NSLock()
    private let hog = OSStatus(kAudioDevicePermissionsError)
    private let opened = ["createTap", "createAggregate", "createProc", "start", "touch"]
    private let closed = ["stop", "destroyProc", "destroyAggregate", "destroyTap"]

    override func setUp() {
        super.setUp()
        AppLog.sink = { [weak self] l in
            guard let self = self else { return }
            self.lock.lock(); self.lines.append(l); self.lock.unlock()
        }
    }

    override func tearDown() { AppLog.sink = nil; super.tearDown() }

    private func logged() -> [String] { lock.lock(); defer { lock.unlock() }; return lines }

    private func defaults() -> UserDefaults {
        let name = TestPrefs.name("beatkey-tap-")
        let d = UserDefaults(suiteName: name)!
        addTeardownBlock { d.removePersistentDomain(forName: name) }
        return d
    }

    private func os(_ major: Int, _ minor: Int) -> OperatingSystemVersion {
        OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 0)
    }

    func testTheCaptureIsChosenByMacOSVersion() {
        XCTAssertNil(MacAudio.pick(os(12, 7)))
        XCTAssertEqual(MacAudio.pick(os(13, 0)), .screen)
        XCTAssertEqual(MacAudio.pick(os(14, 1)), .screen)
        XCTAssertEqual(MacAudio.pick(os(14, 2)), .tap)
        XCTAssertEqual(MacAudio.pick(os(15, 0)), .tap)
        XCTAssertEqual(MacAudio.pick(os(27, 2)), .tap)
        XCTAssertEqual(MacAudio.tap.permission, .audioCapture)
        XCTAssertEqual(MacAudio.screen.permission, .screen)
    }

    func testListenUsesTheChosenCapture() {
        switch MacAudio.current {
        case .tap?:
            XCTAssertTrue(LiveController.realCapture(.system) is TapCapture)
            XCTAssertEqual((LiveController.realCapture(.app(bundleID: "com.avid.ProTools")) as? TapCapture)?.appBundleID, "com.avid.ProTools")
        case .screen?:
            if #available(macOS 13.0, *) { XCTAssertTrue(LiveController.realCapture(.system) is SystemAudioCapture) }
        case nil:
            XCTAssertNil(LiveController.realCapture(.system))
        }
    }

    func testFaultsNameTheStepAndTheStatusAsFourCharactersAndNumber() {
        XCTAssertEqual(HAL.text(hog), "OSStatus '!hog' (560492391)")
        XCTAssertEqual(HAL.text(-50), "OSStatus -50")
        let f = TapFault(step: "create process tap", reason: .status(hog))
        XCTAssertEqual(f.logLine, "ERROR create process tap: OSStatus '!hog' (560492391)")
        XCTAssertTrue(f.isPermission)
        XCTAssertFalse(TapFault(step: "x", reason: .status(-50)).isPermission)
        XCTAssertFalse(TapFault(step: "x", reason: .promptTimedOut).isPermission)
    }

    func testSystemAudioLeavesBeatKeyOut() throws {
        XCTAssertEqual(try TapCapture.scope(app: nil, own: 7), .everyone(except: [7]))
        XCTAssertEqual(try TapCapture.scope(app: [3, 4], own: 7), .only([3, 4]))
        XCTAssertEqual(try TapCapture.scope(app: [], own: 7), .only([]))
        XCTAssertThrowsError(try TapCapture.scope(app: nil, own: nil)) { XCTAssertEqual(($0 as? TapFault)?.reason, .notFound) }
    }

    func testWhichChangesOpenTheTapAgain() {
        XCTAssertTrue(TapChange.outputDevice.needsRebuild(openedAt: 48000))
        XCTAssertTrue(TapChange.alive(false).needsRebuild(openedAt: 48000))
        XCTAssertFalse(TapChange.alive(true).needsRebuild(openedAt: 48000))
        XCTAssertTrue(TapChange.rate(44100).needsRebuild(openedAt: 48000))
        XCTAssertFalse(TapChange.rate(48000).needsRebuild(openedAt: 48000))
    }

    func testMonoFeedReachesTheAnalyzersRate() {
        let hw = FakeTapHardware()
        let feed = MonoFeed(label: "test")
        var total = 0
        hw.audio = { total += feed.process($0, rate: 48000).count }
        for _ in 0..<10 { hw.play(0.1) }
        XCTAssertLessThanOrEqual(total, 44100)
        XCTAssertGreaterThan(total, 44100 - 4096)
        hw.audio = { XCTAssertEqual(feed.process($0, rate: 44100).prefix(3), [0.5, 0.5, 0.5]) }
        hw.play(0.5, frames: 3)
    }

    // MARK: the rig

    private func rig(_ hw: FakeTapHardware, _ ledger: TapLedger, now: () -> Date = Date.init) throws -> TapRig {
        try TapRig(.everyone(except: [7]), hardware: hw, ledger: ledger, queue: .main, now: now) { _, _ in }
    }

    func testRigOpensAndClosesInOrderAndKeepsTheBooks() throws {
        let hw = FakeTapHardware(), ledger = TapLedger(defaults: defaults()) { _ in }
        let r = try rig(hw, ledger)
        XCTAssertEqual(hw.calls, opened)
        XCTAssertEqual(ledger.records, [r.record])
        XCTAssertTrue(r.record.aggregateUID.hasPrefix(TapRecord.prefix))
        hw.calls = []
        XCTAssertEqual(r.close(), [])
        XCTAssertEqual(hw.calls, closed)
        XCTAssertEqual(ledger.records, [])
        hw.calls = []
        XCTAssertEqual(r.close(), [])
        XCTAssertEqual(hw.calls, [], "closing twice does nothing")
    }

    func testEveryFailedStepUndoesTheStepsBeforeIt() {
        let expected: [(String, [String], String)] = [
            ("createTap", ["createTap"], "create process tap"),
            ("createAggregate", ["createTap", "createAggregate", "destroyTap"], "create aggregate device"),
            ("tapRate", ["createTap", "createAggregate", "destroyAggregate", "destroyTap"], "read tap format"),
            ("createProc", ["createTap", "createAggregate", "createProc", "destroyAggregate", "destroyTap"], "add audio callback"),
            ("start", ["createTap", "createAggregate", "createProc", "start", "destroyProc", "destroyAggregate", "destroyTap"], "start aggregate device"),
            ("touch", opened + closed, "check system audio permission"),
        ]
        for (step, calls, name) in expected {
            let hw = FakeTapHardware(), ledger = TapLedger(defaults: defaults()) { _ in }
            hw.failures[step] = -50
            XCTAssertThrowsError(try rig(hw, ledger)) {
                XCTAssertEqual($0 as? TapFault, TapFault(step: name, reason: .status(-50)))
            }
            XCTAssertEqual(hw.calls, calls, step)
            XCTAssertEqual(ledger.records, [], step)
        }
    }

    func testAggregateFollowsTheTapsRate() throws {
        let hw = FakeTapHardware(), ledger = TapLedger(defaults: defaults()) { _ in }
        hw.tapFormatRate = 96000
        let r = try rig(hw, ledger)
        XCTAssertEqual(r.rate, 96000)
        XCTAssertEqual(hw.deviceRate, 96000)
        XCTAssertTrue(hw.calls.contains("setRate"))
    }

    func testAnUnansweredPopUpIsItsOwnFault() {
        let hw = FakeTapHardware(), ledger = TapLedger(defaults: defaults()) { _ in }
        var t = Date(timeIntervalSince1970: 0)
        hw.onCreateProc = { t += 60 }
        XCTAssertThrowsError(try rig(hw, ledger, now: { t })) { XCTAssertEqual(($0 as? TapFault)?.reason, .promptTimedOut) }
        XCTAssertEqual(hw.calls.suffix(3), ["destroyProc", "destroyAggregate", "destroyTap"])
    }

    func testAFailedCloseStaysInTheBooksForTheNextLaunch() throws {
        let hw = FakeTapHardware(), d = defaults()
        let ledger = TapLedger(defaults: d) { _ in }
        let r = try rig(hw, ledger)
        hw.failures["destroyAggregate"] = -50
        XCTAssertEqual(r.close(), [TapFault(step: "destroy aggregate device", reason: .status(-50))])
        XCTAssertEqual(TapLedger(defaults: d) { _ in }.records, [r.record])
    }

    func testSweepDestroysOnlyWhatTheBooksSayIsOurs() {
        let hw = FakeTapHardware(), d = defaults()
        let left = TapRecord(), gone = TapRecord()
        let before = TapLedger(defaults: d) { _ in }
        before.add(left); before.add(gone)
        hw.existing = [left.aggregateUID, left.tapUUID.uuidString]
        var said: [String] = []
        let ledger = TapLedger(defaults: d) { said.append($0) }
        ledger.sweepOnce(hw)
        XCTAssertEqual(hw.calls, ["find", "destroyAggregate", "destroyTap", "find"])
        XCTAssertEqual(ledger.records, [])
        XCTAssertTrue(said[0].contains("aggregate destroyed, tap destroyed"), said[0])
        XCTAssertTrue(said[1].contains("aggregate already gone, tap already gone"), said[1])
        hw.calls = []
        ledger.add(TapRecord()); ledger.sweepOnce(hw)
        XCTAssertEqual(hw.calls, [], "never again in the same run: the books now hold live taps")
    }

    // MARK: the capture

    private struct Bench {
        let hw: FakeTapHardware
        let work: DispatchQueue
        let ledger: TapLedger
        let permission: TapPermission
        let capture: TapCapture
        let heard = Box<[Float]>([])
        let errors = Box<[String]>([])
        let drops = Box<[CaptureDrop]>([])

        func start() {
            capture.onDrop = { drops.value.append($0) }
            capture.start(onSamples: { heard.value += $0 }, onError: { errors.value.append($0) })
            work.sync {}
        }
        func settle() {
            work.sync {}
            let done = DispatchSemaphore(value: 0)
            work.asyncAfter(deadline: .now() + TapCapture.settle + 0.1) { done.signal() }
            done.wait()
        }
    }

    private final class Box<T> {
        var value: T
        init(_ v: T) { value = v }
    }

    private func bench(app: String? = nil, open: Bool = true, processes: @escaping () -> [AudioObjectID] = { [21] },
                       _ set: (FakeTapHardware) -> Void = { _ in }) -> Bench {
        let d = defaults(), hw = FakeTapHardware(), work = DispatchQueue(label: "tap-tests")
        set(hw)
        let ledger = TapLedger(defaults: d) { _ in }
        let permission = TapPermission(hardware: hw, defaults: d, ledger: ledger, work: work)
        return Bench(hw: hw, work: work, ledger: ledger, permission: permission,
                     capture: TapCapture(app: app, hardware: hw, ledger: ledger, permission: permission, work: work,
                                         isOpen: { _ in open }, processes: { _ in processes() }))
    }

    func testListenToTheMacHearsAudioAndLeavesNothingBehind() {
        let b = bench()
        b.start()
        XCTAssertEqual(b.hw.scopes, [.everyone(except: [7])])
        XCTAssertEqual(b.permission.state, .granted)
        b.hw.play(0.25)
        XCTAssertFalse(b.heard.value.isEmpty)
        b.hw.calls = []
        b.capture.stop(); b.work.sync {}
        XCTAssertEqual(b.hw.calls, closed)
        XCTAssertTrue(b.hw.watches.allSatisfy(\.cancelled))
        XCTAssertEqual(b.ledger.records, [])
        let n = b.heard.value.count
        b.hw.play(0.25)
        XCTAssertEqual(b.heard.value.count, n, "nothing is heard after stop")
        XCTAssertEqual(b.errors.value, [])
    }

    func testStoppedBeforeItOpenedOpensNothing() {
        let b = bench()
        b.work.suspend()
        b.capture.start(onSamples: { _ in }, onError: { _ in })
        b.capture.stop()
        b.work.resume(); b.work.sync {}
        XCTAssertEqual(b.hw.calls, [])
    }

    func testOneAppTapsItsProcessesAndFollowsNewOnes() {
        let now = Box<[AudioObjectID]>([21])
        let b = bench(app: "com.avid.ProTools", processes: { now.value })
        b.start()
        XCTAssertEqual(b.hw.scopes, [.only([21])])
        now.value = [21, 22]
        b.work.sync { b.hw.reactions[.processList]?() }
        XCTAssertEqual(b.hw.retargets, [[21, 22]])
        b.work.sync { b.hw.reactions[.processList]?() }
        XCTAssertEqual(b.hw.retargets.count, 1, "the same processes change nothing")
        b.capture.stop(); b.work.sync {}
    }

    func testAppNotOpenIsGoneAndTapsNothing() {
        let b = bench(app: "com.avid.ProTools", open: false)
        b.start()
        XCTAssertEqual(b.drops.value, [.gone(why: "not open")])
        XCTAssertEqual(b.hw.calls, [])
    }

    func testAppQuitIsToldOnce() {
        let b = bench(app: "com.avid.ProTools")
        b.start()
        b.capture.appQuit(); b.capture.appQuit(); b.work.sync {}
        XCTAssertEqual(b.drops.value, [.gone(why: "app quit")])
        b.capture.stop(); b.work.sync {}
    }

    func testNotAllowedSaysWhereToAllowAndLogsTheStatus() {
        let b = bench { $0.failures["touch"] = OSStatus(kAudioDevicePermissionsError) }
        b.start()
        XCTAssertEqual(b.errors.value, [MacAudio.tap.permissionText])
        XCTAssertEqual(b.permission.state, .denied)
        XCTAssertEqual(b.hw.calls, opened + closed)
        XCTAssertTrue(logged().contains { $0.contains("ERROR check system audio permission: OSStatus '!hog' (560492391)") }, "\(logged())")
    }

    func testAnyOtherFailureIsLoggedWithItsStepAndSaidPlainly() {
        let b = bench { $0.failures["createAggregate"] = OSStatus(kAudioHardwareIllegalOperationError) }
        b.start()
        XCTAssertEqual(b.errors.value, ["COULDN'T HEAR THE MAC'S AUDIO · USE REPORT TO SEND US THE LOG"])
        XCTAssertEqual(b.permission.state, .notDetermined)
        XCTAssertTrue(logged().contains { $0.contains("ERROR create aggregate device: OSStatus 'nope' (1852797029)") }, "\(logged())")
    }

    func testOutputDeviceChangeOpensTheTapAgainOnce() {
        let b = bench()
        b.start()
        b.hw.calls = []
        b.work.sync { b.hw.reactions[.outputDevice]?(); b.hw.reactions[.outputDevice]?() }
        b.settle()
        XCTAssertEqual(b.hw.calls, closed + opened)
        XCTAssertEqual(b.drops.value, [])
        b.capture.stop(); b.work.sync {}
        XCTAssertEqual(b.ledger.records, [])
    }

    func testRateChangeOpensTheTapAgainAtTheNewRate() {
        let b = bench()
        b.start()
        b.work.sync { b.hw.reactions[.tapFormat]?() }
        b.settle()
        XCTAssertEqual(b.hw.calls, opened, "same rate: left alone")
        b.hw.tapFormatRate = 44100
        b.work.sync { b.hw.reactions[.tapFormat]?() }
        b.settle()
        XCTAssertEqual(b.hw.deviceRate, 44100)
        b.capture.stop(); b.work.sync {}
    }

    func testReopenThatFailsTriesOnceMoreThenSaysSo() {
        let b = bench()
        b.start()
        b.hw.failures["createTap"] = -50
        b.work.sync { b.hw.reactions[.outputDevice]?() }
        b.settle()
        XCTAssertEqual(b.drops.value, [.waiting])
        XCTAssertEqual(b.errors.value, [])
        let done = expectation(description: "second try")
        b.work.asyncAfter(deadline: .now() + InputRecovery.retryDelay + 0.2) { done.fulfill() }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(b.errors.value, ["COULDN'T HEAR THE MAC'S AUDIO · USE REPORT TO SEND US THE LOG"])
        XCTAssertEqual(b.ledger.records, [])
    }

    func testFirstListenStartsTheTapStraightAwaySoMacOSAsksOnlyForAudio() {
        let b = bench()
        XCTAssertEqual(b.permission.state, .notDetermined)
        b.start()
        XCTAssertEqual(b.hw.calls, opened, "no check first: the aggregate's first start is where macOS asks")
        XCTAssertEqual(b.permission.state, .granted)
        let log = logged()
        XCTAssertTrue(log.contains { $0.contains("permissions: system audio recording not-asked; starting the tap, macOS asks on its first start") }, "\(log)")
        XCTAssertTrue(log.contains { $0.hasSuffix("permissions: system audio recording is allowed") }, "\(log)")
        XCTAssertTrue(log.contains { $0.contains("system audio: tapping all apps at 48000 Hz") }, "\(log)")
        b.capture.stop(); b.work.sync {}
        b.start()
        XCTAssertFalse(logged().filter { $0.contains("starting the tap, macOS asks") }.count > 1, "granted: not said again")
        b.capture.stop(); b.work.sync {}
    }

    func testRefusedTapFailsLoudAndNeverFallsBack() {
        let b = bench { $0.failures["touch"] = OSStatus(kAudioDevicePermissionsError) }
        b.start()
        let done = expectation(description: "longer than any retry")
        b.work.asyncAfter(deadline: .now() + InputRecovery.retryDelay + TapCapture.settle + 0.2) { done.fulfill() }
        wait(for: [done], timeout: 5)
        XCTAssertEqual(b.errors.value, [MacAudio.tap.permissionText], "one error, said once")
        XCTAssertEqual(b.drops.value, [])
        XCTAssertEqual(b.hw.calls, opened + closed, "never opened again, never anything else")
        XCTAssertEqual(b.hw.scopes, [.everyone(except: [7])])
        XCTAssertTrue(b.heard.value.isEmpty)
        let log = logged()
        for line in ["ERROR check system audio permission: OSStatus '!hog' (560492391) (all apps)",
                     "permissions: macOS refused system audio recording; opening the permission guide",
                     "permissions: system audio recording is not allowed"] {
            XCTAssertTrue(log.contains { $0.hasSuffix(line) }, "\(line) in \(log)")
        }
    }

    func testListenOnATapMacThatFailsStopsAndNeverSwitchesSource() {
        guard MacAudio.current == .tap else { return }
        let b = bench { $0.failures["createTap"] = OSStatus(kAudioHardwareIllegalOperationError) }
        let pipe = LiveTests.FakePipe()
        var asked: [LiveSource] = []
        let c = LiveController(settings: LiveSettings(defaults: defaults(), systemAvailable: true),
                               launch: { _, _, _ in pipe }, makeCapture: { s in asked.append(s); return b.capture })
        c.start()
        b.work.sync {}
        let hop = expectation(description: "main hop")
        DispatchQueue.main.async { hop.fulfill() }
        wait(for: [hop], timeout: 1)
        XCTAssertEqual(asked, [.system])
        XCTAssertEqual(c.state, .failed(TapCapture.text(TapFault(step: "create process tap", reason: .status(-1)))))
        XCTAssertTrue(pipe.closed)
        XCTAssertTrue(logged().contains { $0.contains("ERROR create process tap: OSStatus 'nope'") }, "\(logged())")
    }

    // MARK: the permission

    func testPermissionIsUnknownUntilAskedThenRemembered() {
        let hw = FakeTapHardware(), d = defaults(), work = DispatchQueue(label: "tap-tests")
        let ledger = TapLedger(defaults: d) { _ in }
        let p = TapPermission(hardware: hw, defaults: d, ledger: ledger, work: work)
        XCTAssertEqual(p.state, .notDetermined)
        p.ask(); work.sync {}
        XCTAssertEqual(p.state, .granted)
        XCTAssertEqual(hw.calls, opened + closed)
        XCTAssertEqual(ledger.records, [])
        XCTAssertEqual(TapPermission(hardware: hw, defaults: d, ledger: ledger, work: work).state, .granted)
    }

    func testOnlyMacOSRefusingIsRememberedAsNotAllowed() {
        let hw = FakeTapHardware(), d = defaults(), work = DispatchQueue(label: "tap-tests")
        var t = Date(timeIntervalSince1970: 1000)
        let p = TapPermission(hardware: hw, defaults: d, ledger: TapLedger(defaults: d) { _ in }, work: work, now: { t })
        hw.failures["createAggregate"] = -50
        let told = expectation(forNotification: PermissionEvents.changed, object: nil)
        p.ask(); work.sync {}
        XCTAssertEqual(p.state, .notDetermined, "a fault is not an answer")
        XCTAssertFalse(p.isAsking)
        wait(for: [told], timeout: 5)
        hw.failures = ["touch": hog]
        p.ask(); work.sync {}
        XCTAssertEqual(p.state, .denied)
        hw.failures = ["createAggregate": -50]
        t += TapPermission.recheckGap
        p.recheck(); work.sync {}
        XCTAssertEqual(p.state, .denied, "a fault does not undo a refusal either")
    }

    func testRecheckOnlyAfterARefusalAndNotTooOften() {
        let hw = FakeTapHardware(), d = defaults(), work = DispatchQueue(label: "tap-tests")
        var t = Date(timeIntervalSince1970: 1000)
        let p = TapPermission(hardware: hw, defaults: d, ledger: TapLedger(defaults: d) { _ in }, work: work, now: { t })
        p.recheck(); work.sync {}
        XCTAssertEqual(hw.calls, [], "never asked: a recheck would put the pop-up up")
        hw.failures["touch"] = hog
        p.ask(); work.sync {}
        XCTAssertEqual(p.state, .denied)
        hw.calls = []; hw.failures = [:]
        p.recheck(); work.sync {}
        XCTAssertEqual(hw.calls, [], "too soon")
        t += TapPermission.recheckGap
        p.recheck(); work.sync {}
        XCTAssertEqual(p.state, .granted)
    }

    func testRemovedPermissionIsNoticedAtTheNextListen() {
        let b = bench { $0.failures["touch"] = OSStatus(kAudioDevicePermissionsError) }
        b.permission.record(granted: true)
        b.start()
        XCTAssertEqual(b.permission.state, .denied)
    }
}
