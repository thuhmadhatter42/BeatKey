import CoreAudio
import Foundation

struct HALFault: Error, Equatable {
    let status: OSStatus
}

enum HAL {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func text(_ status: OSStatus) -> String {
        let bits = UInt32(bitPattern: status)
        let bytes = [24, 16, 8, 0].map { UInt8((bits >> $0) & 0xFF) }
        guard bytes.allSatisfy({ (32...126).contains($0) }) else { return "OSStatus \(status)" }
        return "OSStatus '\(String(decoding: bytes, as: UTF8.self))' (\(status))"
    }

    static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func check(_ status: OSStatus) throws {
        guard status == noErr else { throw HALFault(status: status) }
    }

    static func value<T>(_ type: T.Type, _ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> T {
        var addr = address(selector)
        let raw = UnsafeMutableRawPointer.allocate(byteCount: MemoryLayout<T>.size, alignment: MemoryLayout<T>.alignment)
        defer { raw.deallocate() }
        var size = UInt32(MemoryLayout<T>.size)
        try check(AudioObjectGetPropertyData(object, &addr, 0, nil, &size, raw))
        return raw.load(as: T.self)
    }

    static func string(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> String {
        guard let cf = try value(Unmanaged<CFString>?.self, object, selector) else {
            throw HALFault(status: kAudioHardwareUnspecifiedError)
        }
        return cf.takeRetainedValue() as String
    }

    static func objects(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws -> [AudioObjectID] {
        var addr = address(selector)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(object, &addr, 0, nil, &size))
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        try check(AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &ids))
        return Array(ids.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
    }

    static func object<Q>(for qualifier: Q, _ selector: AudioObjectPropertySelector) throws -> AudioObjectID? {
        var addr = address(selector)
        var id = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        try check(withUnsafePointer(to: qualifier) {
            AudioObjectGetPropertyData(system, &addr, UInt32(MemoryLayout<Q>.size), UnsafeRawPointer($0), &size, &id)
        })
        return id == kAudioObjectUnknown ? nil : id
    }

    static func set<T>(_ value: T, _ object: AudioObjectID, _ selector: AudioObjectPropertySelector) throws {
        var addr = address(selector)
        try check(withUnsafePointer(to: value) {
            AudioObjectSetPropertyData(object, &addr, 0, nil, UInt32(MemoryLayout<T>.size), UnsafeRawPointer($0))
        })
    }
}

final class HALWatch {
    private let object: AudioObjectID
    private let selector: AudioObjectPropertySelector
    private let queue: DispatchQueue
    private let block: AudioObjectPropertyListenerBlock

    init(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector, queue: DispatchQueue,
         changed: @escaping () -> Void) throws {
        self.object = object
        self.selector = selector
        self.queue = queue
        block = { _, _ in changed() }
        var addr = HAL.address(selector)
        try HAL.check(AudioObjectAddPropertyListenerBlock(object, &addr, queue, block))
    }

    func cancel() {
        var addr = HAL.address(selector)
        AudioObjectRemovePropertyListenerBlock(object, &addr, queue, block)
    }
}
