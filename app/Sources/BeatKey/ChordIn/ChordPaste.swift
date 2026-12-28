import AppKit

final class ChordPaste {
    static let vKey: CGKeyCode = 9
    static let cKey: CGKeyCode = 8
    static let passMark: Int64 = 0x4265_4B79

    private struct Armed {
        let chord: ClipChord
        let change: Int
        var copiedIn: pid_t?
        let onPaste: (ClipChord, pid_t) -> Void
    }

    private let lock = NSLock()
    private var armed: Armed?
    private var tap: CFMachPort?

    var frontPid: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
    var writer: (pid_t) -> ClipWriter? = { ClipWriters.writer(pid: $0) }
    var changeCount: () -> Int = { NSPasteboard.general.changeCount }
    var typing: (pid_t) -> Bool = { AXElement.app(pid: $0).focusedElement.map(AXRunner.takesTyping) ?? false }
    var mayListen: () -> Bool = { SystemPermissions.isGranted(.accessibility) }

    func arm(_ chord: ClipChord, change: Int, onPaste: @escaping (ClipChord, pid_t) -> Void) {
        lock.lock()
        armed = Armed(chord: chord, change: change, copiedIn: frontPid(), onPaste: onPaste)
        lock.unlock()
        listen()
    }

    static func isPaste(key: Int64, flags: CGEventFlags, mark: Int64) -> Bool {
        let held = flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        return key == Int64(vKey) && held == .maskCommand && mark != passMark
    }

    static let anyCopyHolds: [CGEventFlags] = [[], .maskCommand, .maskControl]

    static func isCopy(key: Int64, flags: CGEventFlags, mark: Int64, holding: [CGEventFlags] = [.maskCommand]) -> Bool {
        let held = flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl])
        return (key == Int64(cKey) || key == 7) && holding.contains(held) && mark != passMark
    }

    static func passOn() { press(vKey) }

    static func press(_ key: CGKeyCode) {
        for down in [true, false] {
            guard let e = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: down) else { continue }
            e.flags = .maskCommand
            e.setIntegerValueField(.eventSourceUserData, value: passMark)
            e.post(tap: .cghidEventTap)
        }
    }

    private func listen() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: true)
            return
        }
        guard mayListen() else { return }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                eventsOfInterest: CGEventMask(1 << CGEventType.keyDown.rawValue),
                                callback: { _, type, event, info in
                                    guard let info else { return Unmanaged.passUnretained(event) }
                                    let me = Unmanaged<ChordPaste>.fromOpaque(info).takeUnretainedValue()
                                    return me.takes(type, event) ? nil : Unmanaged.passUnretained(event)
                                }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { AppLog.log("chord in: paste listener could not start"); return }
        let thread = Thread {
            CFRunLoopAddSource(CFRunLoopGetCurrent(), CFMachPortCreateRunLoopSource(nil, tap, 0), .commonModes)
            CFRunLoopRun()
        }
        thread.name = "beatkey.chord-paste"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    func takes(_ type: CGEventType, _ event: CGEvent) -> Bool {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return false
        }
        let key = event.getIntegerValueField(.keyboardEventKeycode)
        let mark = event.getIntegerValueField(.eventSourceUserData)
        if type == .keyDown, ChordPaste.isCopy(key: key, flags: event.flags, mark: mark, holding: ChordPaste.anyCopyHolds) {
            let held = !event.flags.isDisjoint(with: [.maskCommand, .maskControl])
            if let pid = frontPid(), writer(pid)?.copies(key: key, flags: event.flags, mark: mark) == true, held || !typing(pid) {
                disarm()
                AppLog.log("chord in: a copy in the DAW took Command-V back from the chord")
            }
            return false
        }
        guard type == .keyDown, ChordPaste.isPaste(key: key, flags: event.flags, mark: mark) else { return false }
        lock.lock()
        let now = armed
        lock.unlock()
        guard let now, changeCount() == now.change else {
            if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
            return false
        }
        guard let pid = frontPid(), writer(pid)?.takesPaste(copiedInIt: now.copiedIn == pid) == true else { return false }
        handedOver()
        now.onPaste(now.chord, pid)
        return true
    }

    private func handedOver() {
        lock.lock()
        armed?.copiedIn = nil
        lock.unlock()
    }

    private func disarm() {
        lock.lock()
        armed = nil
        lock.unlock()
    }
}
