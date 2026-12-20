import AppKit

struct AXPlan {
    var tempo: [[AXStep]] = []
    var key: [[AXStep]] = []
}

enum AXPlans {
    static func bpmText(_ bpm: Double) -> String {
        let s = String(format: "%.2f", bpm)
        return s.hasSuffix(".00") ? String(s.dropLast(3)) : s
    }

    static func plan(_ d: DAW, bpm: Double?, tonic: (pc: Int, minor: Bool)?) -> AXPlan {
        switch d {
        case .proTools: return proTools(bpm: bpm, tonic: tonic)
        case .logic: return logic(bpm: bpm, tonic: tonic)
        case .studioOne: return studioOne(bpm: bpm, tonic: tonic)
        default: return AXPlan()
        }
    }

    static let ok = AXMatch(roles: ["AXButton"], labels: ["OK"])

    static let ptStart = "1|1|000"

    static func proTools(bpm: Double?, tonic: (pc: Int, minor: Bool)?) -> AXPlan {
        var p = AXPlan()
        if let bpm {
            p.tempo = [[
                .press(AXMatch(roles: ["AXButton"], labels: ["Add Tempo Change"])),
                .window(["Tempo Change"]),
                .expect([ProToolsIDs.tempoLocation], ptStart, .time),
                .set([ProToolsIDs.tempoBPM], bpmText(bpm), .tempo(bpm)),
                .press(ok), .waitClosed,
            ]]
        }
        if let t = tonic {
            p.key = [[
                .menu(ProToolsIDs.addKeyChange),
                .window(["Key Change"]),
                .choose([t.minor ? "Minor Keys" : "Major Keys"]),
                .choose(KeyNames.names(t.pc, minor: t.minor)),
                .expect([ProToolsIDs.keyFrom], ptStart, .time),
                .check(["Edit Pitched Tracks"], false),
                .press(ok), .waitClosed,
            ]]
        }
        return p
    }

    static func logic(bpm: Double?, tonic: (pc: Int, minor: Bool)?) -> AXPlan {
        var p = AXPlan()
        let tempo = AXMatch(labels: ["Tempo", "Tempo display"]).helped("Indicates the playback or recording speed")
        if let bpm { p.tempo = [[.typeInto(tempo, bpmText(bpm), .tempo(bpm))]] }
        if let t = tonic {
            let keyDisplay = AXMatch(labels: ["Key Signature", "Key Signature display", "Key"]).helped("Indicates the key signature of the project")
            let names = KeyNames.names(t.pc, minor: t.minor)
            p.key = [[
                .optional(.press(AXMatch(roles: ["AXButton"], labels: ["Go to Beginning"]).helped("Move the playhead to the start of the project"))),
                .popup(keyDisplay, names),
            ]]
        }
        return p
    }

    static func studioOne(bpm: Double?, tonic: (pc: Int, minor: Bool)?) -> AXPlan {
        var p = AXPlan()
        if let bpm {
            let v = bpmText(bpm)
            p.tempo = [
                [.set(["Tempo"], v, .tempo(bpm))],
                [.menu([["Song"], ["Song Setup…", "Song Setup"]]), .window(["Song Setup"]), .set(["Tempo"], v, .tempo(bpm)), .press(ok), .waitClosed],
            ]
        }
        if let t = tonic {
            p.key = [[.popup(AXMatch(labels: ["Key", "Key Signature", "Song Key"]), KeyNames.names(t.pc, minor: t.minor))]]
        }
        return p
    }
}

struct AXResult: Equatable {
    var tempoSet = false
    var keySet = false
    var tempoError: String?
    var keyError: String?
    var log: [String] = []
}

enum AXSend {
    static func dialogs(_ plan: AXPlan) -> [String] {
        (plan.tempo + plan.key).flatMap { $0 }.flatMap { step -> [String] in
            if case .window(let t) = step { return t }
            return []
        }
    }

    static func run(_ plan: AXPlan, runner: () -> AXRunner) -> AXResult {
        var r = AXResult()
        var stuck: String?
        let probe = runner()
        let titles = dialogs(plan)
        if let open = probe.app.windows.first(where: { w in titles.contains { AXText.same(w.title, $0) } }) {
            stuck = "the \(open.title ?? "dialog") dialog is already open; close it first"
            probe.note("not started: \(stuck!)")
        }
        func job(_ name: String, _ routes: [[AXStep]]) -> (Bool, String?) {
            if let s = stuck { return (false, s) }
            var errors: [String] = []
            for (i, steps) in routes.enumerated() {
                let x = runner()
                x.note("\(name) route \(i + 1) of \(routes.count)")
                do { try x.run(steps); r.log += x.log; x.note("\(name) set"); return (true, nil) }
                catch {
                    x.note("\(name) route \(i + 1) failed: \(error)")
                    errors.append("\(error)")
                    if !x.cancelDialog() { stuck = "\(x.scope.title ?? "a dialog") would not close" }
                    r.log += x.log
                    if let s = stuck { errors.append(s); break }
                }
            }
            return (false, errors.joined(separator: "; "))
        }
        if !plan.tempo.isEmpty { (r.tempoSet, r.tempoError) = job("tempo", plan.tempo) }
        if !plan.key.isEmpty { (r.keySet, r.keyError) = job("key", plan.key) }
        return r
    }
}

struct AXDAWDriver: DAWDriver {
    let daw: DAW

    func send(_ p: SendPayload) throws -> String {
        let app = try AXDAWDriver.preflight(daw, p)
        let r = AXDAWDriver.run(app, AXPlans.plan(daw, bpm: p.bpm, tonic: p.tonic))
        return try AXDAWDriver.report(daw, p, r)
    }

    static func preflight(_ d: DAW, _ p: SendPayload) throws -> NSRunningApplication {
        guard p.bpm != nil || p.tonic != nil else { throw DAWError("No BPM or key yet; nothing sent.") }
        if let b = p.bpm, !AXFieldKind.tempoRange.contains(b) {
            throw DAWError(String(format: "Tempo %.2f is outside 20-999 BPM; nothing sent.", b))
        }
        guard SystemPermissions.isGranted(.accessibility) else {
            AppLog.log("daw send: accessibility not allowed; nothing sent (the permission guide takes it from here)")
            throw AXPermissionPending()
        }
        guard let app = AXApps.running(d) else { throw DAWError("\(d.name) is not open.") }
        return app
    }

    static func run(_ app: NSRunningApplication, _ plan: AXPlan) -> AXResult {
        let tree = AXElement.app(pid: app.processIdentifier)
        let focus = AXFocus.begin(app, app: tree)
        defer { focus.end(app) }
        return AXSend.run(plan) { AXRunner(app: tree, pid: app.processIdentifier) }
    }

    static func report(_ d: DAW, _ p: SendPayload, _ r: AXResult) throws -> String {
        var done: [String] = [], missed: [String] = []
        if let bpm = p.bpm {
            if r.tempoSet { done.append(String(format: "tempo %.2f", bpm)) }
            else { missed.append("tempo (\(r.tempoError ?? "not found"))") }
        }
        if let k = p.keyText {
            if r.keySet { done.append("key \(k)") } else { missed.append("key (\(r.keyError ?? "not found"))") }
        }
        var out = done.isEmpty ? "" : "Set in \(d.name): " + done.joined(separator: ", ") + "."
        if p.bpm == nil { out += (out.isEmpty ? "" : " ") + "No BPM yet; tempo left alone." }
        if !missed.isEmpty {
            out += (out.isEmpty ? "" : " ") + "Could not set " + missed.joined(separator: "; ") + "."
        }
        AppLog.log("daw send: result \(out)")
        if done.isEmpty { throw DAWError(out) }
        return out
    }
}
