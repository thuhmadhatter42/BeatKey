import AppKit

enum ProToolsIDs {
    static let tempoLocation = "tlcS"
    static let tempoBPM = "tvlS"
    static let keyFrom = "strt"
    static let addKeyChange: [[String]] = [["Event"], ["Add Key Change…", "Add Key Change"]]
    static let tempoRuler: [[String]] = [["View"], ["Rulers"], ["Tempo"]]
}

struct ProToolsKey: Equatable {
    let pc: Int
    let minor: Bool
    let name: String

    static func parse(_ shown: String) -> ProToolsKey? {
        var t = shown.trimmingCharacters(in: .whitespaces)
        if AXText.shownSelected(t) { t = String(t.dropFirst(AXText.selectedPrefix.count)).trimmingCharacters(in: .whitespaces) }
        let parts = t.split(separator: " ")
        guard parts.count == 2, ["major", "minor"].contains(parts[1].lowercased()) else { return nil }
        let minor = parts[1].lowercased() == "minor"
        guard let k = KeyNames.parse(String(parts[0]) + (minor ? "m" : "")) else { return nil }
        return ProToolsKey(pc: k.pitchClass, minor: minor, name: t)
    }
}

enum ProToolsTempoMode: Equatable {
    case manual(Double?)
    case ruler
    case unknown(String)
}

struct ProToolsSendFailed: Error, CustomStringConvertible {
    let description: String
    let lcd: String
}

struct ProToolsSend {
    var session: (() throws -> String) throws -> String
    var tempoMode: () -> ProToolsTempoMode
    var rulerTempo: () throws -> Double
    var runAX: (AXPlan) -> AXResult
    var readKey: () throws -> ProToolsKey

    static let tolerance = 0.01
    static let manualRefusal = "Pro Tools is in Manual Tempo (Conductor off), so a Tempo ruler change would not play; turn the Conductor on and send again"

    enum Check: Equatable {
        case read(String)
        case failed(String)
        var ok: Bool { if case .read = self { return true }; return false }
    }

    static func sentBPM(_ bpm: Double) -> Double { (bpm * 100).rounded() / 100 }

    func send(_ p: SendPayload) throws -> String {
        try session {
            var tempo: Check?
            var plan = AXPlans.proTools(bpm: nil, tonic: p.tonic)
            if let bpm = p.bpm {
                let mode = tempoMode()
                log("Pro Tools tempo mode \(mode)")
                if case .manual = mode { tempo = .failed(ProToolsSend.manualRefusal) }
                else { plan.tempo = AXPlans.proTools(bpm: bpm, tonic: nil).tempo }
            }
            let r = plan.tempo.isEmpty && plan.key.isEmpty ? AXResult() : runAX(plan)
            if let bpm = p.bpm, tempo == nil {
                tempo = r.tempoSet ? rulerCheck(bpm) : .failed("not set: \(r.tempoError ?? "no route ran")")
            }
            let key = p.tonic.map { want in r.keySet ? keyCheck(want) : .failed("not set: \(r.keyError ?? "no route ran")") }
            return try ProToolsSend.verdict(p, tempo: tempo, key: key)
        }
    }

    private func rulerCheck(_ bpm: Double) -> Check {
        let want = ProToolsSend.sentBPM(bpm)
        do {
            let got = try rulerTempo()
            return abs(got - want) <= ProToolsSend.tolerance ? .read(String(format: "%.2f", got))
                : .failed(String(format: "Pro Tools reads %.2f, not %.2f", got, want))
        } catch {
            return .failed("could not read the tempo back: \(error)")
        }
    }

    private func keyCheck(_ want: (pc: Int, minor: Bool)) -> Check {
        do {
            let got = try readKey()
            return got.pc == want.pc && got.minor == want.minor ? .read(got.name) : .failed("Pro Tools reads \(got.name)")
        } catch {
            return .failed("could not read the key back: \(error)")
        }
    }

    static func verdict(_ p: SendPayload, tempo: Check?, key: Check?) throws -> String {
        var parts: [String] = []
        if let tempo { parts.append(tempo.ok ? "tempo \(text(tempo))" : "tempo NOT set (\(text(tempo)))") }
        if let key { parts.append(key.ok ? "key \(text(key))" : "key NOT set (\(text(key)))") }
        let failed = [tempo, key].compactMap { $0 }.filter { !$0.ok }.count
        if failed == 0 {
            var out = "Set in Pro Tools and read back: " + parts.joined(separator: ", ") + "."
            if p.bpm == nil { out += " No BPM yet; tempo left alone." }
            log("Pro Tools reads " + parts.joined(separator: ", ") + " (as sent)")
            return out
        }
        let line = "Pro Tools: " + parts.joined(separator: "; ") + "."
        AppLog.log("ERROR send: " + line)
        let missed = [tempo.flatMap { $0.ok ? nil : "TEMPO" }, key.flatMap { $0.ok ? nil : "KEY" }].compactMap { $0 }
        throw ProToolsSendFailed(description: line, lcd: "PRO TOOLS: \(missed.joined(separator: " AND ")) NOT SET")
    }

    private static func text(_ c: Check) -> String {
        switch c {
        case .read(let s), .failed(let s): return s
        }
    }

    private static func log(_ line: String) { AppLog.log("send: " + line) }
    private func log(_ line: String) { ProToolsSend.log(line) }
}

extension ProToolsSend {
    static func live(_ c: PTSLClient, _ app: NSRunningApplication, driver: ProToolsDriver) -> ProToolsSend {
        let tree = AXElement.app(pid: app.processIdentifier)
        let pid = app.processIdentifier
        return ProToolsSend(
            session: { body in
                let kept = try c.call(.getTimelineSelection, ["location_type": "TLType_BarsBeats"])
                try ProToolsSend.place(c, at: AXPlans.ptStart)
                defer { ProToolsSend.restore(c, kept) }
                let focus = AXFocus.begin(app, app: tree)
                defer { focus.end(app) }
                return try body()
            },
            tempoMode: { ProToolsSend.mode(c) },
            rulerTempo: { try driver.sessionTempo(c) },
            runAX: { plan in
                let shown = plan.tempo.isEmpty ? false : ProToolsSend.revealTempoRuler(tree)
                defer { if shown { ProToolsSend.hideTempoRuler(tree) } }
                return AXSend.run(plan) { AXRunner(app: tree, pid: pid) }
            },
            readKey: { try ProToolsSend.readKey(tree, pid: pid) })
    }

    static func mode(_ c: PTSLClient) -> ProToolsTempoMode {
        do {
            let r = try c.call(.getSessionTempoMode)
            switch r["mode"] as? String {
            case "STMode_Manual": return .manual((r["manual_tempo_bpm"] as? NSNumber)?.doubleValue)
            case "STMode_Ruler": return .ruler
            default: return .unknown("mode \(r["mode"] ?? "missing")")
            }
        } catch {
            return .unknown("\(error)")
        }
    }

    static func place(_ c: PTSLClient, at bb: String) throws {
        _ = try c.call(.setTimelineSelection, ["play_start_marker_time": bb, "in_time": bb, "out_time": bb,
                                               "location_type": "TLType_BarsBeats"])
        let now = try c.call(.getTimelineSelection, ["location_type": "TLType_BarsBeats"])
        guard let at = now["in_time"] as? String, AXFieldKind.digits(at) == AXFieldKind.digits(bb) else {
            throw DAWError("Pro Tools did not move its insertion to \(bb) (it reads \(now["in_time"] ?? "nothing")).")
        }
        log("Pro Tools insertion at \(bb) for the send")
    }

    static func restore(_ c: PTSLClient, _ kept: [String: Any]) {
        var body: [String: Any] = ["location_type": "TLType_BarsBeats"]
        for k in ["play_start_marker_time", "in_time", "out_time"] {
            if let v = kept[k] as? String { body[k] = v.trimmingCharacters(in: .whitespaces) }
        }
        do {
            _ = try c.call(.setTimelineSelection, body)
            log("Pro Tools selection put back to \(body["in_time"] ?? "-")-\(body["out_time"] ?? "-")")
        } catch {
            AppLog.log("ERROR send: Pro Tools selection not put back: \(error)")
        }
    }

    static func revealTempoRuler(_ app: AXNode) -> Bool {
        guard let item = AXFind.menuItem(ProToolsIDs.tempoRuler, in: app) else {
            AppLog.log("ERROR send: no View › Rulers › Tempo menu item in Pro Tools")
            return false
        }
        guard item.menuMark == nil else { return false }
        item.perform(kAXPressAction)
        log("Pro Tools Tempo ruler was hidden: shown for the send")
        return true
    }

    static func hideTempoRuler(_ app: AXNode) {
        guard let item = AXFind.menuItem(ProToolsIDs.tempoRuler, in: app), item.menuMark != nil else {
            AppLog.log("ERROR send: Pro Tools Tempo ruler could not be hidden again")
            return
        }
        item.perform(kAXPressAction)
        log("Pro Tools Tempo ruler hidden again")
    }

    static func readKey(_ app: AXNode, pid: pid_t, keys: AXKeys = CGKeys(), timeout: TimeInterval = 3) throws -> ProToolsKey {
        let x = AXRunner(app: app, pid: pid, keys: keys, timeout: timeout)
        defer { x.cancelDialog() }
        try x.run([.menu(ProToolsIDs.addKeyChange), .window(["Key Change"]), .expect([ProToolsIDs.keyFrom], AXPlans.ptStart, .time)])
        let w = x.scope
        guard let shown = AXFind.all(AXMatch(roles: ["AXButton"]), in: w).lazy.compactMap({ b in b.allText.first(where: AXText.shownSelected) }).first else {
            throw DAWError("the Key Change dialog shows no selected key")
        }
        let minor = AXFind.first(AXMatch(roles: ["AXRadioButton"], labels: ["Minor Keys"]), in: w)?.valueText == "1"
        guard let k = ProToolsKey.parse(shown), k.minor == minor else {
            throw DAWError("the Key Change dialog shows \"\(shown)\" with \(minor ? "Minor" : "Major") Keys on")
        }
        x.note("read back key \(k.name) at \(AXPlans.ptStart)")
        return k
    }
}
