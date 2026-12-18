import CoreAudio
import Foundation

enum TapScope: Equatable {
    case everyone(except: [AudioObjectID])
    case only([AudioObjectID])
}

struct TapFault: Error, Equatable {
    enum Reason: Equatable {
        case status(OSStatus)
        case promptTimedOut
        case notFound
    }

    let step: String
    let reason: Reason

    var isPermission: Bool { reason == .status(kAudioDevicePermissionsError) }

    var why: String {
        switch reason {
        case .status(let s): return HAL.text(s)
        case .promptTimedOut: return "the macOS permission pop-up was not answered in \(Int(TapRig.promptLimit)) s"
        case .notFound: return "Core Audio does not list it"
        }
    }

    var logLine: String { "ERROR \(step): \(why)" }
}

struct TapRecord: Codable, Equatable {
    static let prefix = "com.jshriver.beatkey.listen."
    let aggregateUID: String
    let tapUUID: UUID

    init() {
        tapUUID = UUID()
        aggregateUID = TapRecord.prefix + tapUUID.uuidString
    }
}

protocol TapWatch: AnyObject {
    func cancel()
}

extension HALWatch: TapWatch {}

enum TapNews: Equatable {
    case aggregateAlive
    case aggregateRate
    case tapFormat
    case outputDevice
    case processList
}

protocol TapHardware: AnyObject {
    func ownProcess() throws -> AudioObjectID?
    func createTap(_ scope: TapScope, uuid: UUID) throws -> AudioObjectID
    func destroyTap(_ tap: AudioObjectID) throws
    func createAggregate(_ record: TapRecord) throws -> AudioObjectID
    func destroyAggregate(_ aggregate: AudioObjectID) throws
    func tapRate(_ tap: AudioObjectID) throws -> Double
    func aggregateRate(_ aggregate: AudioObjectID) throws -> Double
    func setAggregateRate(_ rate: Double, _ aggregate: AudioObjectID) throws
    func isAlive(_ aggregate: AudioObjectID) throws -> Bool
    func createProc(_ aggregate: AudioObjectID, queue: DispatchQueue,
                    audio: @escaping (UnsafeMutableAudioBufferListPointer) -> Void) throws -> AudioDeviceIOProcID
    func destroyProc(_ proc: AudioDeviceIOProcID, _ aggregate: AudioObjectID) throws
    func start(_ aggregate: AudioObjectID, _ proc: AudioDeviceIOProcID) throws
    func stop(_ aggregate: AudioObjectID, _ proc: AudioDeviceIOProcID) throws
    func touchDescription(_ tap: AudioObjectID) throws
    func retarget(_ tap: AudioObjectID, to processes: [AudioObjectID]) throws
    func find(_ record: TapRecord) throws -> (aggregate: AudioObjectID?, tap: AudioObjectID?)
    func watch(_ news: TapNews, tap: AudioObjectID, aggregate: AudioObjectID, queue: DispatchQueue,
               changed: @escaping () -> Void) throws -> TapWatch
}

final class TapRig {
    static let promptLimit: TimeInterval = 59

    let record: TapRecord
    private(set) var tap = AudioObjectID(kAudioObjectUnknown)
    private(set) var aggregate = AudioObjectID(kAudioObjectUnknown)
    private(set) var rate = 0.0
    private let hardware: TapHardware
    private let ledger: TapLedger
    private var undo: [(step: String, run: () throws -> Void)] = []

    static func step<T>(_ name: String, _ run: () throws -> T) throws -> T {
        do { return try run() }
        catch let f as HALFault { throw TapFault(step: name, reason: .status(f.status)) }
    }

    init(_ scope: TapScope, hardware: TapHardware, ledger: TapLedger, queue: DispatchQueue,
         now: () -> Date = Date.init,
         audio: @escaping (UnsafeMutableAudioBufferListPointer, Double) -> Void) throws {
        self.hardware = hardware
        self.ledger = ledger
        record = TapRecord()
        do { try open(scope, queue: queue, now: now, audio: audio) }
        catch {
            for f in close() { ledger.say(f.logLine) }
            throw error
        }
    }

    private func open(_ scope: TapScope, queue: DispatchQueue, now: () -> Date,
                      audio: @escaping (UnsafeMutableAudioBufferListPointer, Double) -> Void) throws {
        let hw = hardware
        ledger.add(record)
        let t = try TapRig.step("create process tap") { try hw.createTap(scope, uuid: record.tapUUID) }
        tap = t
        undo.append(("destroy process tap", { try hw.destroyTap(t) }))

        let a = try TapRig.step("create aggregate device") { try hw.createAggregate(record) }
        aggregate = a
        undo.append(("destroy aggregate device", { try hw.destroyAggregate(a) }))

        let wanted = try TapRig.step("read tap format") { try hw.tapRate(t) }
        if try TapRig.step("read aggregate rate", { try hw.aggregateRate(a) }) != wanted {
            try TapRig.step("set aggregate rate to \(Int(wanted)) Hz") { try hw.setAggregateRate(wanted, a) }
        }
        rate = wanted

        let asked = now()
        let proc = try TapRig.step("add audio callback") {
            try hw.createProc(a, queue: queue) { audio($0, wanted) }
        }
        undo.append(("remove audio callback", { try hw.destroyProc(proc, a) }))
        guard now().timeIntervalSince(asked) < TapRig.promptLimit else {
            throw TapFault(step: "add audio callback", reason: .promptTimedOut)
        }

        try TapRig.step("start aggregate device") { try hw.start(a, proc) }
        undo.append(("stop aggregate device", { try hw.stop(a, proc) }))
        try checkPermission()
    }

    func checkPermission() throws {
        try TapRig.step("check system audio permission") { try hardware.touchDescription(tap) }
    }

    func retarget(_ processes: [AudioObjectID]) throws {
        try TapRig.step("change the tapped processes") { try hardware.retarget(tap, to: processes) }
    }

    @discardableResult
    func close() -> [TapFault] {
        var faults: [TapFault] = []
        for u in undo.reversed() {
            do { try TapRig.step(u.step, u.run) }
            catch let f as TapFault { faults.append(f) }
            catch { faults.append(TapFault(step: u.step, reason: .notFound)) }
        }
        undo = []
        if faults.isEmpty { ledger.remove(record) }
        return faults
    }
}

final class TapLedger {
    static let key = "listen.openTaps"

    let say: (String) -> Void
    private let defaults: UserDefaults
    private var swept = false

    init(defaults: UserDefaults = .standard, say: @escaping (String) -> Void) {
        self.defaults = defaults
        self.say = say
    }

    private(set) var records: [TapRecord] {
        get { defaults.data(forKey: TapLedger.key).flatMap { try? JSONDecoder().decode([TapRecord].self, from: $0) } ?? [] }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: TapLedger.key) }
    }

    func add(_ r: TapRecord) { records.append(r) }
    func remove(_ r: TapRecord) { records.removeAll { $0 == r } }

    func sweepOnce(_ hardware: TapHardware) {
        guard !swept else { return }
        swept = true
        for r in records {
            do {
                let found = try TapRig.step("find a tap left by an earlier run") { try hardware.find(r) }
                if let a = found.aggregate { try TapRig.step("destroy a left-over aggregate device") { try hardware.destroyAggregate(a) } }
                if let t = found.tap { try TapRig.step("destroy a left-over process tap") { try hardware.destroyTap(t) } }
                say("system audio: left-over tap \(r.aggregateUID): aggregate \(found.aggregate == nil ? "already gone" : "destroyed"), "
                    + "tap \(found.tap == nil ? "already gone" : "destroyed")")
                remove(r)
            } catch let f as TapFault {
                say("\(f.logLine) (\(r.aggregateUID))")
            } catch {
                say("ERROR find a tap left by an earlier run: \(error)")
            }
        }
    }
}
