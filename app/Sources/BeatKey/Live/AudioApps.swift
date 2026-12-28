import AppKit
import CoreAudio
import Darwin
import Foundation

/// An open app Listen can be pointed at (Listen's Input > Add App submenu).
struct AudioApp: Equatable {
    let bundleID: String
    let name: String
    let pid: pid_t
}

struct AudioProcess: Equatable {
    let object: AudioObjectID
    let pid: pid_t
    let bundleID: String?
    let isPlaying: Bool
}

enum AudioApps {
    struct Listing: Equatable {
        let apps: [AudioApp]
        let playingCount: Int
    }

    // MARK: pure (tested)

    /// Playing apps first, then the rest; each group A-Z ignoring case (ties by bundle id).
    static func ordered(_ apps: [AudioApp], playing: Set<String>) -> [AudioApp] {
        func before(_ a: AudioApp, _ b: AudioApp) -> Bool {
            let c = a.name.caseInsensitiveCompare(b.name)
            return c == .orderedSame ? a.bundleID < b.bundleID : c == .orderedAscending
        }
        let on = apps.filter { playing.contains($0.bundleID) }.sorted(by: before)
        let off = apps.filter { !playing.contains($0.bundleID) }.sorted(by: before)
        return on + off
    }

    static func owner(of proc: AudioProcess, among apps: [AudioApp], parentOf: (pid_t) -> pid_t?,
                      responsibleFor: (pid_t) -> pid_t? = { _ in nil }) -> AudioApp? {
        if let hit = apps.first(where: { $0.pid == proc.pid }) { return hit }
        if let id = proc.bundleID,
           let hit = apps.first(where: { id == $0.bundleID || id.hasPrefix($0.bundleID + ".") }) { return hit }
        var pid = proc.pid
        for _ in 0..<8 {
            guard let parent = parentOf(pid), parent > 1 else { break }
            if let hit = apps.first(where: { $0.pid == parent }) { return hit }
            pid = parent
        }
        guard let responsible = responsibleFor(proc.pid) else { return nil }
        return apps.first { $0.pid == responsible }
    }

    static func playingIDs(processes: [AudioProcess], apps: [AudioApp], parentOf: (pid_t) -> pid_t?,
                           responsibleFor: (pid_t) -> pid_t? = { _ in nil }) -> Set<String> {
        Set(processes.filter(\.isPlaying).compactMap {
            owner(of: $0, among: apps, parentOf: parentOf, responsibleFor: responsibleFor)?.bundleID
        })
    }

    static func objects(of bundleID: String, processes: [AudioProcess], apps: [AudioApp],
                        parentOf: (pid_t) -> pid_t?, responsibleFor: (pid_t) -> pid_t? = { _ in nil }) -> [AudioObjectID] {
        processes.filter { owner(of: $0, among: apps, parentOf: parentOf, responsibleFor: responsibleFor)?.bundleID == bundleID }
            .map(\.object).sorted()
    }

    static func listing(apps: [AudioApp], processes: [AudioProcess]?,
                        parentOf: (pid_t) -> pid_t?, responsibleFor: (pid_t) -> pid_t? = { _ in nil }) -> Listing {
        guard let procs = processes else {
            noteUnavailable()
            let l = Listing(apps: ordered(apps, playing: []), playingCount: 0)
            AppLog.log("add app: list built, \(l.apps.count) apps, playing-now unknown (A-Z only)")
            return l
        }
        let playing = playingIDs(processes: procs, apps: apps, parentOf: parentOf, responsibleFor: responsibleFor)
        let l = Listing(apps: ordered(apps, playing: playing), playingCount: apps.filter { playing.contains($0.bundleID) }.count)
        AppLog.log("add app: list built, \(l.apps.count) apps, \(l.playingCount) playing")
        return l
    }

    // MARK: the system

    static func current() -> Listing {
        listing(apps: openApps(), processes: processes(), parentOf: parentPID, responsibleFor: responsiblePID)
    }

    /// Every open regular (Dock) app with a bundle id, one per bundle id; Beat Key itself is left
    /// out (its own sound is never captured).
    static func openApps() -> [AudioApp] {
        let me = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications.compactMap { r in
            guard r.activationPolicy == .regular, !r.isTerminated, let id = r.bundleIdentifier, id != me,
                  seen.insert(id).inserted else { return nil }
            return AudioApp(bundleID: id, name: r.localizedName ?? id, pid: r.processIdentifier)
        }
    }

    static func runningBundleIDs() -> Set<String> { Set(openApps().map(\.bundleID)) }

    /// An app's name for the Input readout; the bundle id when it isn't open or installed.
    static func displayName(bundleID: String) -> String {
        if let n = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first?.localizedName { return n }
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: "")
        }
        return bundleID
    }

    static func processes() -> [AudioProcess]? {
        guard #available(macOS 14.2, *) else { return nil }
        let ids: [AudioObjectID]
        do { ids = try HAL.objects(HAL.system, kAudioHardwarePropertyProcessObjectList) }
        catch {
            AppLog.log("ERROR read the Core Audio process list: \((error as? HALFault).map { HAL.text($0.status) } ?? "\(error)")")
            return nil
        }
        let out: [AudioProcess] = ids.compactMap { obj in
            guard let running = try? HAL.value(UInt32.self, obj, kAudioProcessPropertyIsRunningOutput),
                  let pid = try? HAL.value(pid_t.self, obj, kAudioProcessPropertyPID) else { return nil }
            return AudioProcess(object: obj, pid: pid, bundleID: try? HAL.string(obj, kAudioProcessPropertyBundleID),
                                isPlaying: running != 0)
        }
        if out.count < ids.count { AppLog.log("audio processes: \(ids.count - out.count) of \(ids.count) could not be read") }
        return out
    }

    static func objects(of bundleID: String) -> [AudioObjectID] {
        objects(of: bundleID, processes: processes() ?? [], apps: openApps(), parentOf: parentPID,
                responsibleFor: responsiblePID)
    }

    static func parentPID(_ pid: pid_t) -> pid_t? {
        var info = proc_bsdinfo()
        let n = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        return n == Int32(MemoryLayout<proc_bsdinfo>.size) ? pid_t(info.pbi_ppid) : nil
    }

    private typealias ResponsibleCall = @convention(c) (pid_t) -> pid_t

    private static let responsibleCall: ResponsibleCall? = {
        guard let found = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_get_pid_responsible_for_pid") else {
            AppLog.log("ERROR audio processes: this macOS does not say which app a helper works for; Safari's sound can't be told apart")
            return nil
        }
        return unsafeBitCast(found, to: ResponsibleCall.self)
    }()

    private static let refusedLock = NSLock()
    private static var refusedLogged = false

    static func responsiblePID(_ pid: pid_t) -> pid_t? {
        guard let call = responsibleCall else { return nil }
        let app = call(pid)
        guard app > 0 else {
            refusedLock.lock(); defer { refusedLock.unlock() }
            if !refusedLogged {
                refusedLogged = true
                AppLog.log("ERROR audio processes: macOS did not say which app process \(pid) works for")
            }
            return nil
        }
        return app == pid ? nil : app
    }

    // MARK: the "can't say what is playing" log, once

    private static let noteLock = NSLock()
    private static var unavailableLogged = false

    private static func noteUnavailable() {
        noteLock.lock(); defer { noteLock.unlock() }
        guard !unavailableLogged else { return }
        unavailableLogged = true
        let v = ProcessInfo.processInfo.operatingSystemVersion
        AppLog.log("add app: playing-now is not available on macOS \(v.majorVersion).\(v.minorVersion) "
                   + "(Core Audio process list needs 14.2 or newer, or it refused); the app list is A-Z only")
    }

    static func resetUnavailableLogForTests() {
        noteLock.lock(); unavailableLogged = false; noteLock.unlock()
    }
}
