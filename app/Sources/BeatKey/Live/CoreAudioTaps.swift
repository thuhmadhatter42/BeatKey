import CoreAudio
import Foundation

@available(macOS 14.2, *)
final class CoreAudioTaps: TapHardware {
    static let tapName = "Beat Key Listen"

    func ownProcess() throws -> AudioObjectID? {
        try HAL.object(for: getpid(), kAudioHardwarePropertyTranslatePIDToProcessObject)
    }

    func createTap(_ scope: TapScope, uuid: UUID) throws -> AudioObjectID {
        let d: CATapDescription
        switch scope {
        case .everyone(let out): d = CATapDescription(stereoGlobalTapButExcludeProcesses: out)
        case .only(let ids): d = CATapDescription(stereoMixdownOfProcesses: ids)
        }
        d.name = CoreAudioTaps.tapName
        d.uuid = uuid
        d.isPrivate = true
        d.muteBehavior = .unmuted
        var id = AudioObjectID(kAudioObjectUnknown)
        try HAL.check(AudioHardwareCreateProcessTap(d, &id))
        guard id != kAudioObjectUnknown else { throw HALFault(status: kAudioHardwareBadObjectError) }
        return id
    }

    func destroyTap(_ tap: AudioObjectID) throws { try HAL.check(AudioHardwareDestroyProcessTap(tap)) }

    func createAggregate(_ record: TapRecord) throws -> AudioObjectID {
        let plan: [String: Any] = [
            kAudioAggregateDeviceNameKey: CoreAudioTaps.tapName,
            kAudioAggregateDeviceUIDKey: record.aggregateUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: record.tapUUID.uuidString,
                                               kAudioSubTapDriftCompensationKey: true]],
        ]
        var id = AudioObjectID(kAudioObjectUnknown)
        try HAL.check(AudioHardwareCreateAggregateDevice(plan as CFDictionary, &id))
        guard id != kAudioObjectUnknown else { throw HALFault(status: kAudioHardwareBadObjectError) }
        return id
    }

    func destroyAggregate(_ aggregate: AudioObjectID) throws { try HAL.check(AudioHardwareDestroyAggregateDevice(aggregate)) }

    func tapRate(_ tap: AudioObjectID) throws -> Double {
        let rate = try HAL.value(AudioStreamBasicDescription.self, tap, kAudioTapPropertyFormat).mSampleRate
        guard rate > 0 else { throw HALFault(status: kAudioDeviceUnsupportedFormatError) }
        return rate
    }

    func aggregateRate(_ aggregate: AudioObjectID) throws -> Double {
        try HAL.value(Float64.self, aggregate, kAudioDevicePropertyNominalSampleRate)
    }

    func setAggregateRate(_ rate: Double, _ aggregate: AudioObjectID) throws {
        try HAL.set(Float64(rate), aggregate, kAudioDevicePropertyNominalSampleRate)
    }

    func isAlive(_ aggregate: AudioObjectID) throws -> Bool {
        try HAL.value(UInt32.self, aggregate, kAudioDevicePropertyDeviceIsAlive) != 0
    }

    func createProc(_ aggregate: AudioObjectID, queue: DispatchQueue,
                    audio: @escaping (UnsafeMutableAudioBufferListPointer) -> Void) throws -> AudioDeviceIOProcID {
        var proc: AudioDeviceIOProcID?
        try HAL.check(AudioDeviceCreateIOProcIDWithBlock(&proc, aggregate, queue) { _, input, _, _, _ in
            audio(UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input)))
        })
        guard let p = proc else { throw HALFault(status: kAudioHardwareUnspecifiedError) }
        return p
    }

    func destroyProc(_ proc: AudioDeviceIOProcID, _ aggregate: AudioObjectID) throws {
        try HAL.check(AudioDeviceDestroyIOProcID(aggregate, proc))
    }

    func start(_ aggregate: AudioObjectID, _ proc: AudioDeviceIOProcID) throws { try HAL.check(AudioDeviceStart(aggregate, proc)) }
    func stop(_ aggregate: AudioObjectID, _ proc: AudioDeviceIOProcID) throws { try HAL.check(AudioDeviceStop(aggregate, proc)) }

    private func description(_ tap: AudioObjectID) throws -> CATapDescription {
        guard let d = try HAL.value(Unmanaged<CATapDescription>?.self, tap, kAudioTapPropertyDescription) else {
            throw HALFault(status: kAudioHardwareUnspecifiedError)
        }
        return d.takeRetainedValue()
    }

    private func set(_ description: CATapDescription, _ tap: AudioObjectID) throws {
        try withExtendedLifetime(description) {
            try HAL.set(Unmanaged.passUnretained(description), tap, kAudioTapPropertyDescription)
        }
    }

    func touchDescription(_ tap: AudioObjectID) throws { try set(try description(tap), tap) }

    func retarget(_ tap: AudioObjectID, to processes: [AudioObjectID]) throws {
        let d = try description(tap)
        d.processes = processes
        try set(d, tap)
    }

    func find(_ record: TapRecord) throws -> (aggregate: AudioObjectID?, tap: AudioObjectID?) {
        (try HAL.object(for: record.aggregateUID as CFString, kAudioHardwarePropertyTranslateUIDToDevice),
         try HAL.object(for: record.tapUUID.uuidString as CFString, kAudioHardwarePropertyTranslateUIDToTap))
    }

    func watch(_ news: TapNews, tap: AudioObjectID, aggregate: AudioObjectID, queue: DispatchQueue,
               changed: @escaping () -> Void) throws -> TapWatch {
        switch news {
        case .aggregateAlive: return try HALWatch(aggregate, kAudioDevicePropertyDeviceIsAlive, queue: queue, changed: changed)
        case .aggregateRate: return try HALWatch(aggregate, kAudioDevicePropertyNominalSampleRate, queue: queue, changed: changed)
        case .tapFormat: return try HALWatch(tap, kAudioTapPropertyFormat, queue: queue, changed: changed)
        case .outputDevice: return try HALWatch(HAL.system, kAudioHardwarePropertyDefaultOutputDevice, queue: queue, changed: changed)
        case .processList: return try HALWatch(HAL.system, kAudioHardwarePropertyProcessObjectList, queue: queue, changed: changed)
        }
    }
}
