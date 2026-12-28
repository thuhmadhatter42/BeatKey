import AppKit
import SwiftUI

enum DAW: String, CaseIterable {
    case proTools, ableton, logic, reaper, bitwig, studioOne, flStudio, reason, cubase

    var name: String {
        switch self {
        case .proTools: return "Pro Tools"
        case .ableton: return "Ableton Live"
        case .logic: return "Logic Pro"
        case .reaper: return "REAPER"
        case .bitwig: return "Bitwig Studio"
        case .studioOne: return "Studio One"
        case .flStudio: return "FL Studio"
        case .reason: return "Reason"
        case .cubase: return "Cubase"
        }
    }

    var bundlePrefixes: [String] {
        switch self {
        case .proTools: return [SelectionHost.proTools.bundlePrefix]
        case .ableton: return [SelectionHost.ableton.bundlePrefix]
        case .logic: return ["com.apple.logic"]
        case .reaper: return [SelectionHost.reaper.bundlePrefix]
        case .bitwig: return ["com.bitwig."]
        case .studioOne: return ["com.presonus.studioone", "com.fender.studiopro"]
        case .flStudio: return ["com.image-line.flstudio"]
        case .reason: return ["com.propellerheads.reason", "com.reasonstudios.reason"]
        case .cubase: return ["com.steinberg.cubase", "com.steinberg.nuendo"]
        }
    }
    var namePrefixes: [String] {
        switch self {
        case .proTools: return SelectionHost.proTools.namePrefixes
        case .ableton: return SelectionHost.ableton.namePrefixes
        case .logic: return ["Logic Pro"]
        case .reaper: return SelectionHost.reaper.namePrefixes
        case .bitwig: return ["Bitwig Studio"]
        case .studioOne: return ["Studio One", "Studio Pro"]
        case .flStudio: return ["FL Studio"]
        case .reason: return ["Reason"]
        case .cubase: return ["Cubase", "Nuendo"]
        }
    }

    static func from(bundleID: String?, name: String?) -> DAW? {
        if let b = bundleID?.lowercased(), let d = allCases.first(where: { $0.bundlePrefixes.contains { b.hasPrefix($0.lowercased()) } }) { return d }
        if let n = name, let d = allCases.first(where: { $0.namePrefixes.contains { n == $0 || n.hasPrefix($0 + " ") } }) { return d }
        return nil
    }

    var gets: String {
        switch self {
        case .proTools: return "tempo and key at bar 1, through its Tempo Change and Key Change dialogs (PTSL has no tempo or key setter for other apps), read back before it says sent"
        case .logic, .studioOne: return "tempo and key, set in its transport through Accessibility"
        case .ableton: return "tempo and key (Live 12; Live 11 tempo only), through Beat Key's Remote Script"
        case .reaper: return "tempo, through Beat Key's ReaScript (REAPER has no project key)"
        case .bitwig: return "tempo, through Beat Key's controller script (Bitwig has no project key)"
        case .flStudio, .reason, .cubase: return "a MIDI file with tempo and key to import (no outside control of tempo)"
        }
    }

    var canAnalyzeSelection: Bool { SelectionHost.of(bundleID: bundlePrefixes[0], name: "") != nil }
}

struct SendPayload: Equatable {
    let bpm: Double?
    let key: String?
    var trackName: String = "Beat Key"

    init(bpm: Double?, key: String?, trackName: String = "Beat Key") {
        self.bpm = bpm.flatMap { $0 > 0 ? $0 : nil }
        self.key = key
        self.trackName = trackName
    }

    init(_ r: Result) {
        self.init(bpm: MidiExport.bpmValue(r), key: r.keyInUse?.name,
                  trackName: (r.name as NSString).deletingPathExtension)
    }

    var tonic: (pc: Int, minor: Bool)? { key.flatMap(KeyNames.parse).map { ($0.pitchClass, $0.minor) } }

    var text: String {
        [bpm.map { String(format: "%.2f BPM", $0) }, keyText].compactMap { $0 }.joined(separator: " · ")
    }
    var keyText: String? {
        guard let k = key, let t = tonic else { return nil }
        let root = k.hasSuffix("m") ? String(k.dropLast()) : k
        return "\(root) \(t.minor ? "minor" : "major")"
    }
}

struct SendOutcome {
    let daw: DAW
    let ok: Bool
    let message: String
    var permission: AXPermissionPending? = nil
    var lcd: String? = nil
}

struct SetupNeeded: Error {
    let title: String
    let message: String
    let button: String
    let install: (() throws -> Void)?
}

struct DAWError: Error, CustomStringConvertible {
    let description: String
    init(_ s: String) { description = s }
}

protocol DAWDriver {
    var daw: DAW { get }
    func send(_ p: SendPayload) throws -> String
    func selectionAudio() throws -> [URL]
}

extension DAWDriver {
    func selectionAudio() throws -> [URL] {
        throw DAWError("\(daw.name) does not tell other apps what is selected. Export the clip and drop it on Beat Key.")
    }
}

enum DAWDrivers {
    static func driver(_ d: DAW) -> DAWDriver {
        switch d {
        case .proTools: return ProToolsDriver()
        case .ableton: return AbletonDriver()
        case .reaper: return ReaperDriver()
        case .bitwig: return BitwigDriver()
        case .logic, .studioOne: return AXDAWDriver(daw: d)
        case .flStudio, .reason, .cubase: return MidiFileDriver(daw: d)
        }
    }
}

final class DAWWatcher: ObservableObject {
    static let shared = DAWWatcher()
    @Published private(set) var last: DAW?
    private var token: NSObjectProtocol?
    private var before: Before = .unseen

    enum Before: Equatable { case unseen, other, daw(DAW) }

    private init() {
        let ws = NSWorkspace.shared
        if let f = ws.frontmostApplication { activated(f) }
        token = ws.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            if let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication { self?.activated(app) }
        }
    }

    private func activated(_ app: NSRunningApplication) {
        guard app != .current else { return }
        let d = DAW.from(bundleID: app.bundleIdentifier, name: app.localizedName)
        before = d.map(Before.daw) ?? .other
        if let d { last = d }
    }

    var handingOver: DAW? { DAWWatcher.handingOver(before: before, running: running) }

    static func handingOver(before: Before, running: [DAW]) -> DAW? {
        switch before {
        case .daw(let d): return d
        case .other: return nil
        case .unseen: return running.first
        }
    }

    var running: [DAW] {
        let apps = NSWorkspace.shared.runningApplications
        return DAW.allCases.filter { d in apps.contains { DAW.from(bundleID: $0.bundleIdentifier, name: $0.localizedName) == d } }
    }

    var target: DAW? { DAWWatcher.pick(last: last, running: running) }

    static func pick(last: DAW?, running: [DAW]) -> DAW? {
        if let l = last, running.contains(l) { return l }
        return running.first
    }
}

enum DAWSendController {
    private static let queue = DispatchQueue(label: "beatkey.dawsend")

    private static var busy = false

    static func plan(_ p: SendPayload) -> String? {
        if p.bpm == nil && p.tonic == nil { return nil }
        return p.bpm == nil ? "key only (no BPM yet)" : (p.tonic == nil ? "tempo only (no key)" : "tempo and key")
    }

    static func send(_ r: Result, toAll: Bool) {
        let p = SendPayload(r)
        guard let what = plan(p) else { return refuse("no BPM and no key in the reading on show", lcd: SendNotice.noReading) }
        guard !busy else { return refuse("already sending", lcd: SendNotice.busy) }
        let w = DAWWatcher.shared
        let targets = toAll ? w.running : w.target.map { [$0] } ?? []
        guard !targets.isEmpty else { return refuse("no DAW open", lcd: SendNotice.noDAW) }
        AppLog.log("send to DAW: \(what) [\(p.text)] to \(targets.map(\.name).joined(separator: ", "))")
        busy = true
        queue.async {
            var outcomes: [SendOutcome] = []
            for d in targets { outcomes.append(run(d) { try DAWDrivers.driver(d).send(p) }) }
            DispatchQueue.main.async {
                busy = false
                for o in outcomes {
                    let line = "\(o.daw.name) \(o.ok ? "ok" : o.permission != nil ? "needs Accessibility" : "failed"): \(o.message)"
                    AppLog.log(o.ok || o.permission != nil ? "send to DAW: \(line)" : "ERROR send: \(line)")
                }
                if outcomes.allSatisfy({ $0.permission != nil }) {
                    PermissionGuide.shared.need(.accessibility, why: "Send to DAW")
                    return
                }
                let line = SendNotice.sent(outcomes)
                if line.failed { NSSound.beep() }
                SendNotice.shared.show(line.text, failed: line.failed)
            }
        }
    }

    static func refuse(_ why: String, lcd: String) {
        AppLog.log("send: refused: \(why); nothing sent")
        NSSound.beep()
        SendNotice.shared.show(lcd, failed: true)
    }

    static func sendQuiet(_ p: SendPayload, to d: DAW, driver: DAWDriver? = nil, completion: @escaping (SendOutcome) -> Void) {
        guard !busy else {
            AppLog.log("send to DAW (plug-in): already sending; refused")
            completion(SendOutcome(daw: d, ok: false, message: "Beat Key is already sending. Try again."))
            return
        }
        guard plan(p) != nil else {
            AppLog.log("send to DAW (plug-in): no BPM and no key; nothing sent")
            completion(SendOutcome(daw: d, ok: false, message: "No BPM to send."))
            return
        }
        let drv = driver ?? DAWDrivers.driver(d)
        AppLog.log("send to DAW (plug-in): [\(p.text)] to \(d.name)")
        busy = true
        queue.async {
            let o = run(d) { try drv.send(p) }
            DispatchQueue.main.async {
                busy = false
                AppLog.log("send to DAW (plug-in): \(o.daw.name) \(o.ok ? "ok" : o.permission != nil ? "needs Accessibility" : "failed"): \(o.message)")
                if o.permission != nil { PermissionGuide.shared.need(.accessibility, why: "SEND BPM from the plug-in") }
                completion(o)
            }
        }
    }

    static func analyzeSelection() {
        guard let d = DAWWatcher.shared.target else {
            AppLog.log("analyze selection: no DAW open")
            alert("No DAW is open", "Analyze Selection reads the selected clip in Pro Tools, Ableton Live or REAPER.")
            return
        }
        selection(in: d) { o, files in
            if o.ok, !files.isEmpty { take(files, from: d) }
            else {
                AppLog.log("analyze selection in \(d.name) failed: \(o.ok ? "nothing came back" : o.message)")
                alert("Could not read the selection in \(d.name)", o.ok ? "Nothing came back." : o.message)
            }
        }
    }

    static func take(_ files: [URL], from d: DAW) { Intake.receive(files, via: "daw selection", from: d) }

    static func selection(in d: DAW, _ done: @escaping (SendOutcome, [URL]) -> Void) {
        queue.async {
            var files: [URL] = []
            let o = run(d) { files = try DAWDrivers.driver(d).selectionAudio(); return "" }
            DispatchQueue.main.async { done(o, files) }
        }
    }

    private static func run(_ d: DAW, _ body: () throws -> String) -> SendOutcome {
        for attempt in 0..<2 {
            do { return SendOutcome(daw: d, ok: true, message: try body()) }
            catch let f as ProToolsSendFailed {
                return SendOutcome(daw: d, ok: false, message: f.description, lcd: f.lcd)
            } catch let a as AXPermissionPending {
                return SendOutcome(daw: d, ok: false, message: a.description, permission: a)
            } catch let s as SetupNeeded {
                guard attempt == 0 else { return SendOutcome(daw: d, ok: false, message: s.message) }
                var go = false
                DispatchQueue.main.sync { go = confirm(s.title, s.message, button: s.button) }
                guard go else { return SendOutcome(daw: d, ok: false, message: "Not set up yet.") }
                do { try s.install?() } catch { return SendOutcome(daw: d, ok: false, message: "\(error)") }
            } catch {
                return SendOutcome(daw: d, ok: false, message: "\(error)")
            }
        }
        return SendOutcome(daw: d, ok: false, message: "Not set up yet.")
    }

    static func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    static func confirm(_ title: String, _ text: String, button: String) -> Bool {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }
}

struct DAWSendMenuItems: View {
    @ObservedObject var engine: Engine
    @ObservedObject var live: LiveController
    @ObservedObject var model: FaceplateModel
    @ObservedObject var shortcuts: ShortcutStore
    @ObservedObject private var watcher = DAWWatcher.shared

    var body: some View {
        let r = PocketState.shown(engine.state, live: live.state, page: model.pager)
        let usable = r.map { $0.bpm != nil || !$0.keys.isEmpty } ?? false
        let target = watcher.target
        Divider()
        Button(target.map { "Send to \($0.name)" } ?? "Send to DAW") { if let r { DAWSendController.send(r, toAll: false) } }
            .quickKey("sendDAW")
            .disabled(!usable)
        Button("Send to All DAWs") { if let r { DAWSendController.send(r, toAll: true) } }
            .quickKey("sendAllDAWs")
            .disabled(!usable)
        Button(target.map { "Analyze Selection in \($0.name)" } ?? "Analyze Selection") { DAWSendController.analyzeSelection() }
            .quickKey("analyzeSelection")
            .disabled(engine.state.isBusy || !(target?.canAnalyzeSelection ?? false))
    }
}

enum DAWFiles {
    static var support: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Beat Key/DAW", isDirectory: true)
    }

    static func script(_ name: String, ext: String) -> String? {
        let main = Bundle.main
        var urls: [URL?] = [main.url(forResource: name, withExtension: ext)]
        urls += Textures.bundleCandidates().map { Bundle(url: $0)?.url(forResource: name, withExtension: ext) }
        for case let u? in urls { if let s = try? String(contentsOf: u, encoding: .utf8) { return s } }
        return nil
    }

    static func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
    }
}
