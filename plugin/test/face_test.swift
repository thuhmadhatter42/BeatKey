import AppKit
import SwiftUI

// plugin/test/face_test.swift: the face without a host (plan steps 9-11), run by plugin/test.sh on both
// slices. Compiled with the face's own sources under module BeatKeyFaceTest. Opens no window on screen:
// the face is drawn offscreen into PNGs (argv[2]) for a person or an agent to read.
//   1. shared code: the 24 key names are the core's (bk_key_index), Board Talk tips <= 60 characters,
//      the plug-in's chord and keyboard help promise no sound,
//      the send contract round-trips and refuses bad payloads
//   2. a real instance fed 16 s of a C-major chord at 120 BPM: the face reads key + BPM through the token
//   3. SEND AUTO-TUNE writes the hand-off to a temp path (never ~/Music), and refuses with no key
//   4. SEND BPM against a fake app: not installed, answers ok + read-back, answers no, never answers,
//      launched and never listening; each ends in one line and one log line
//   5. renders: empty, reading, pinned, Advanced, the DOWNLOAD menu open, a failed send line (the app
//      window's face: FaceplateFace, overnight plan 2026-11-20 §3)
//   5b. DOWNLOAD against a fake app: imported, not installed, never answers; each hand-off failure is one
//      beatkey.log line tagged plugin + host (PluginErrorLog); a face that can't load logs one too
//   6. the MIDI variant (plan step 15): the C side's chord table is the app's Harmony for all 24 keys; a
//      MIDI instance's notes through bkp_view_midi_enable; the face's route lines; the drag-out .mid is
//      MidiExport's bytes; a render with the .MID chip
//   7. failures into beatkey.log: a C refusal through the failure hook, a failed SEND AUTO-TUNE and a failed
//      MIDI drag are each ONE line with their source; every BKP_FAIL_* is a PluginErrorLog.Source

var failures = 0
var checks = 0
func check(_ ok: Bool, _ what: String, file: String = #file, line: Int = #line) {
    checks += 1
    if !ok { failures += 1; print("FAIL \(what) (line \(line))") }
}

func spin(_ secs: Double, until: () -> Bool = { false }) {
    let end = Date().addingTimeInterval(secs)
    while Date() < end && !until() { RunLoop.main.run(until: Date().addingTimeInterval(0.02)) }
}

func settle(_ cond: () -> Bool) -> Bool {
    spin(3, until: cond)
    return cond()
}

func mainWakes(during secs: Double) -> Int {
    var wakes = 0
    let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, 0) { _, _ in wakes += 1 }
    CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
    RunLoop.main.run(until: Date().addingTimeInterval(secs))
    CFRunLoopRemoveObserver(CFRunLoopGetMain(), o, .commonModes)
    return wakes
}

@MainActor func render(_ view: NSView, _ path: String) {
    view.layoutSubtreeIfNeeded()
    // the face draws layer effects (rings, shadows, glows) that cacheDisplay leaves white: SwiftUI's own
    // renderer, as the app's render tests use (macOS 13+; macOS 12 falls back to cacheDisplay)
    if #available(macOS 13.0, *), let face = view as? FaceHostView {
        Pocket.snapshot = true   // the link field is AppKit: offscreen renders draw its stand-in (as the app's tests)
        defer { Pocket.snapshot = false }
        let r = ImageRenderer(content: face.face.rootView.environment(\.colorScheme, .dark))
        r.scale = 2
        if let cg = r.cgImage, let png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) {
            do { try png.write(to: URL(fileURLWithPath: path)) } catch { check(false, "write \(path): \(error)") }
            print("rendered \(path) (\(cg.width / 2)x\(cg.height / 2) pt, ImageRenderer)")
            return
        }
        check(false, "ImageRenderer gave no image for \(path)")
        return
    }
    guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { check(false, "no bitmap for \(path)"); return }
    view.cacheDisplay(in: view.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { check(false, "no PNG for \(path)"); return }
    do { try png.write(to: URL(fileURLWithPath: path)) } catch { check(false, "write \(path): \(error)") }
    print("rendered \(path) (\(Int(view.bounds.width))x\(Int(view.bounds.height)) pt)")
}

/// A host-sized offscreen window (never ordered front) so SwiftUI lays the view out as in a host.
func offscreen(_ v: NSView) -> NSWindow {
    let w = NSWindow(contentRect: v.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    w.contentView = v
    w.appearance = NSAppearance(named: .darkAqua)
    return w
}

func logText(_ dir: String) -> String {
    (try? String(contentsOfFile: dir + "/plugin.log", encoding: .utf8)) ?? ""
}

@main
struct FaceTest {
    static func main() {
        let args = CommandLine.arguments
        guard args.count >= 3 else { print("usage: face_test <weights.bkw> <png dir>"); exit(2) }
        let weights = args[1], shots = args[2]
        let logDir = ProcessInfo.processInfo.environment["BEATKEY_LOG_DIR"] ?? ""
        NSApplication.shared.setActivationPolicy(.prohibited)
        FaceLog.install()

        // ---- 1. shared code
        for (i, k) in KeyNames.all.enumerated() {
            let idx = k.withCString { bk_key_index($0) }
            // core index = 2 * pitch class + minor; KeyNames.all = 12 majors then 12 minors
            let want = i < 12 ? 2 * i : 2 * (i - 12) + 1
            check(Int(idx) == want, "key \(k): core index \(idx), want \(want)")
        }
        check(KeyNames.all.count == 24 && Set(KeyNames.all).count == 24, "24 distinct key names")
        // the plug-in's chord click copies with no sound, and its keyboard does not play: no help line says so
        for line in [HelpText.chords.body, HelpText.chordTip("C"), HelpText.chordHint(), HelpText.keyboard.body] {
            check(!line.lowercased().contains("play"), "plug-in help promises a sound: \(line)")
        }
        check(HelpText.chords.body == "Click to copy MIDI. Drag into a track or MIDI editor.", "plug-in CHORDS tip: \(HelpText.chords.body)")
        check(HelpText.chordTip("C").contains("copy it as MIDI"), "plug-in chord tip says copy")
        check(HelpText.recent.body == "Downloaded files. Pick one to show it in the Finder." && HelpText.recent.body.count <= HelpTip.maxBody,
              "plug-in RECENT tip: \(HelpText.recent.body)")
        check(HelpText.chords.body.count <= HelpTip.maxBody && HelpText.keyboard.body.count <= HelpTip.maxBody, "plug-in tips <= 60")
        var short = FaceState()
        check(short.noBPMLine == "No BPM yet.", "a track before its first BPM: \(short.noBPMLine)")
        short.clips = true
        check(short.noBPMLine == "No BPM yet.", "a clip not read yet: \(short.noBPMLine)")
        short.hasReading = true
        check(short.noBPMLine == "This clip is too short for a BPM.", "a clip read without a BPM: \(short.noBPMLine)")
        var untuned = FaceState()
        untuned.alive = true
        untuned.hasReading = true
        untuned.top = [.init(name: "C", percent: 0), .init(name: "Am", percent: 0), .init(name: "G", percent: 0)]
        check(PluginFace.result(untuned)?.keys.isEmpty == true, "a sound with nothing tonal shows a key: \(PluginFace.result(untuned)?.keys.first?.0 ?? "nil")")
        let req = PluginSend.Request(requestID: "abc", bpm: 141.98, hostBundleID: "com.ableton.live", hostName: "Live", hostPid: 42)
        let back = PluginSend.Request.decode(req.userInfo)
        check(back.request == req && back.refusal == nil, "send request round trip")
        check(PluginSend.Request.decode(["requestID": "x", "proto": 1, "bpm": Double.nan]).refusal != nil, "NaN BPM refused")
        check(PluginSend.Request.decode(["requestID": "x", "proto": 2, "bpm": 120.0]).refusal != nil, "proto 2 refused")
        check(PluginSend.Request.decode(["bpm": 120.0]).requestID == nil, "no requestID refused")
        check(PluginSend.Reply.decode(PluginSend.Reply(requestID: "r", ok: true, message: "m").userInfo)?.ok == true, "reply round trip")

        // ---- 2. a real instance
        var cfg = bkp_config()
        let p: OpaquePointer? = "VST3".withCString { f in weights.withCString { w in "test.face".withCString { h in
            cfg.format = f; cfg.weights_path = w; cfg.host = h; cfg.bundle_id = nil
            return bkp_create(&cfg)
        } } }
        guard let p else { print("FAIL no instance"); exit(1) }
        check(bkp_prepare(p, 44100) == 0, "prepare 44.1 kHz")
        let token = bkp_view_register(p)
        check(token != 0, "token")

        // empty face first
        let emptyView = FaceHostView(token: token)
        let w1 = offscreen(emptyView)
        check(!emptyView.onScreen && !emptyView.model.following, "a face in a window that is not on screen does not follow the instance")
        emptyView.model.refresh()
        spin(0.3)
        check(emptyView.model.state.alive && emptyView.model.state.key == nil, "empty face: alive, no key")
        render(emptyView, shots + "/face-empty.png")

        let face = FaceHostView(token: token)
        let w2 = offscreen(face)
        face.model.start()
        check(face.model.following && logText(logDir).contains("face: following the instance"), "a started face follows the instance")

        // 16 s of C major (C E G) with a click at 120 BPM, fed ~10x real time
        let rate = 44100.0
        var x = [Float](repeating: 0, count: Int(rate * 16))
        for i in 0..<x.count {
            let t = Double(i) / rate
            var v = 0.0
            for f in [261.63, 329.63, 392.0] { v += 0.12 * sin(2 * .pi * f * t) + 0.04 * sin(2 * .pi * 2 * f * t) }
            let since = t.truncatingRemainder(dividingBy: 0.5)
            v += 0.5 * exp(-since * 60) * sin(2 * .pi * 1800 * since)
            x[i] = Float(v)
        }
        var fed = false
        Thread.detachNewThread {
            var at = 0
            while at < x.count {
                let n = min(512, x.count - at)
                x.withUnsafeMutableBufferPointer { buf in
                    let base = UnsafeMutableRawPointer(buf.baseAddress! + at)
                    var ins: [UnsafeRawPointer?] = [UnsafeRawPointer(base), UnsafeRawPointer(base)]
                    var outs: [UnsafeMutableRawPointer?] = [base, base]
                    ins.withUnsafeMutableBufferPointer { i in outs.withUnsafeMutableBufferPointer { o in
                        bkp_process(p, i.baseAddress, 2, o.baseAddress, 2, UInt32(n), 0)
                    } }
                }
                at += n
                if at % 22050 < 512 { usleep(40_000) }
            }
            bkp_set_host_tempo(p, 120)
            DispatchQueue.main.async { fed = true }
        }
        spin(60) { fed && face.model.state.bpm != nil && face.model.state.hostTempo == 120 }
        check(face.model.state.bpm != nil, "the reading reached the following face while the audio thread played")
        spin(0.5)
        let s = face.model.state
        check(s.key == "C", "key read through the token: \(s.key ?? "nil")")
        check(s.bpm.map { abs($0 - 120) < 1.5 } ?? false, "BPM ~120 through the token: \(s.bpm.map { "\($0)" } ?? "nil")")
        check(s.hostTempo == 120, "host tempo through the token")
        check(!s.top.isEmpty, "top keys present")
        render(face, shots + "/face-reading.png")

        face.model.setFactor(.double)
        check(settle { face.model.state.factor == .double }, "×2 reached the face")
        check(face.model.state.factor == .double && face.model.state.bpm.map { abs($0 - 2 * (s.bpm ?? 0)) < 0.01 } ?? false, "×2 applied")
        // the LCD shows the instance's BPM in use once: the factor is not applied twice (review F12)
        for f in [TempoFactor.double, .half, .one] {
            face.model.setFactor(f)
            check(settle { face.model.state.factor == f }, "\(f) reached the face")
            let st = face.model.state
            let shown = PluginFace.result(st).flatMap { Tempo.text($0, factor: st.factor) }.flatMap(Double.init)
            check(shown != nil && st.bpm != nil && abs(shown! - st.bpm!) < 0.051,
                  "\(f): LCD shows \(shown.map { "\($0)" } ?? "nil"), the instance's BPM in use is \(st.bpm.map { "\($0)" } ?? "nil")")
        }
        func lamp(_ s: FaceState) -> (lamp: Lamp, status: String, source: String)? {
            guard case .result(_, _, _, _, let o) = PluginFace.readout(s, cycle: {}) else { return nil }
            return o.live
        }
        do {
            var heard = FaceState()
            heard.alive = true
            heard.hasReading = true
            heard.readings = 1
            heard.top = [.init(name: "C", percent: 31), .init(name: "G", percent: 20), .init(name: "Am", percent: 9)]
            check(lamp(heard)?.lamp == .unsure && lamp(heard)?.status == "UNSURE · C 31 · G 20 · Am 9", "one live reading: \(lamp(heard)?.status ?? "nil")")
            heard.sameKey = KeyLock.readings - 1
            check(lamp(heard)?.lamp == .unsure, "one reading short of the lock: \(lamp(heard)?.status ?? "nil")")
            heard.sameKey = KeyLock.readings
            check(lamp(heard)?.lamp == .locked && lamp(heard)?.status == "LOCKED 31%", "the same key long enough: \(lamp(heard)?.status ?? "nil")")
            heard.sameKey = 0
            heard.file = "beat.wav"
            check(lamp(heard)?.lamp == .unsure, "a weak whole file: \(lamp(heard)?.status ?? "nil")")
            heard.top[0].percent = 35
            check(lamp(heard)?.lamp == .locked && lamp(heard)?.status == "LOCKED 35%", "a sure whole file: \(lamp(heard)?.status ?? "nil")")
            heard.file = nil
            heard.clips = true
            check(lamp(heard)?.lamp == .locked, "a sure clip: \(lamp(heard)?.status ?? "nil")")
            heard.top[0].percent = 34
            check(lamp(heard)?.lamp == .unsure, "a weak clip: \(lamp(heard)?.status ?? "nil")")
        }

        face.model.setFactor(.double)
        face.model.togglePin("Am")
        check(settle { face.model.state.pin == "Am" && face.model.state.factor == .double }, "pin Am reached the face")
        check(face.model.state.pin == "Am" && face.model.state.key == "Am", "pin Am")
        spin(0.3)
        render(face, shots + "/face-pinned-x2.png")
        face.model.togglePin("Am")
        face.model.setFactor(.one)
        check(settle { face.model.state.pin == nil && face.model.state.factor == .one }, "unpin")

        do {
            let before = face.model.state
            check(before.ranking != nil, "the reading carries the core's ranking of all 24 keys")
            if let top = before.top.first?.name {
                face.model.ruleOut(top)
                check(settle { face.model.state.ruledOut != 0 }, "ruling \(top) out woke the face with no refresh")
                let st = face.model.state
                let shown = PluginFace.result(st)
                check(st.ruledOut == KeyRanking.bit(KeyRanking.index(of: top) ?? -1), "the ruling reaches the face: \(st.ruledOut)")
                check(st.key != nil && st.key != top, "key in use after ruling \(top) out: \(st.key ?? "nil")")
                check(shown?.keys.count == 3 && shown?.keys.contains { $0.0 == top } == false, "the face's three choices still hold \(top)")
                check(st.sameKey >= 1 && st.sameKey < KeyLock.readings && lamp(st)?.lamp == .unsure,
                      "the next key is shown sure after \(st.sameKey) readings: \(lamp(st)?.status ?? "nil")")
                check(shown?.keyInUse?.name == st.key, "the face and the sends name different keys: \(shown?.keyInUse?.name ?? "nil") vs \(st.key ?? "nil")")
                face.model.clearRuledOut()
                check(settle { face.model.state.ruledOut == 0 }, "bringing the keys back woke the face with no refresh")
                check(face.model.state.key == top, "the keys came back: \(face.model.state.key ?? "nil")")
            }
        }

        // the face is the app window's: its size, the plug-in's hidden controls
        let full = FaceplateFace.pluginSize(advanced: false)
        let def = FaceHostView.size
        check(FaceSettings.shared.scale == FaceSettings.defaultScale, "a first face opens at the default size (\(FaceSettings.shared.scale))")
        check(face.frame.size == def && face.face.frame.size == def && def.width < full.width, "the face fills its smaller view (\(face.frame.size), full \(full))")
        check(Int(def.width) == Int(BKP_VIEW_W) && Int(def.height) == Int(BKP_VIEW_H), "bkp_view.h size = the face's (\(def))")
        check(PluginFace.state(face.model, settings: .shared).surface == .plugin, "plug-in surface")
        let ps = PluginFace.state(face.model, settings: .shared)
        check(ps.result?.keyInUse?.name == "C", "the face's Result: key C (\(ps.result?.keyInUse?.name ?? "nil"))")
        check(!FaceSurface.plugin.showsFileControls && !FaceSurface.plugin.showsListen && !FaceSurface.plugin.showsSettings
              && !FaceSurface.plugin.showsMini, "hidden in a host: Open Audio + FIND, HOLD + LISTEN, SETTINGS, MINI")

        let settings = FaceSettings.shared
        let wasAdvanced = settings.advanced
        settings.advanced = true
        check(settle { face.frame.size == FaceHostView.size && face.frame.width > def.width }, "Advanced resizes the view: \(face.frame.size)")
        render(face, shots + "/face-advanced.png")
        settings.advanced = false
        check(settle { face.frame.size == def }, "Advanced off: back to \(def)")

        settings.scale = FaceGrip.scale(from: settings.scale, dx: 60, dy: 88, full: full)
        spin(0.2)
        check(face.frame.size == FaceHostView.size && face.frame.width > def.width + 50 && face.face.frame.size == face.frame.size,
              "the corner drag grows the view with the mouse: \(face.frame.size)")
        check(FaceSettings(defaults: UserDefaults(suiteName: ProcessInfo.processInfo.environment["BKP_FACE_SUITE"] ?? "")).scale == settings.scale,
              "the size is remembered")
        check(FaceGrip.scale(from: 0.7, dx: -900, dy: -900, full: full) == FaceSettings.scales.lowerBound
              && FaceGrip.scale(from: 0.7, dx: 9000, dy: 9000, full: full) == FaceSettings.scales.upperBound, "the corner drag stops at both ends")
        settings.scale = FaceSettings.defaultScale
        spin(0.2)
        check(face.frame.size == def, "back at the default size")
        let wheel = PluginFace.actions(face.model, settings: settings)
        func stored() -> Accent {
            FaceSettings(defaults: UserDefaults(suiteName: ProcessInfo.processInfo.environment["BKP_FACE_SUITE"] ?? "")).picked
        }
        wheel.color()
        wheel.pickColor(Accent(64, 170, 255), false)
        check(settings.accent == Accent(64, 170, 255) && stored() == .amber, "the wheel recolors while it drags and saves nothing yet")
        wheel.pickColor(Accent(64, 170, 255), true)
        check(stored() == Accent(64, 170, 255), "letting go saves the color")
        check(PluginFace.state(face.model, settings: settings).wheelColor == Accent(64, 170, 255), "the wheel shows the color picked")
        spin(0.2)
        render(face, shots + "/face-color-wheel.png")
        wheel.pickColor(Accent(255, 0, 0), true)
        check(settings.accent.rgb == (255, 0, 0) && stored().rgb == (255, 0, 0)
              && PluginFace.state(face.model, settings: settings).wheelColor == Accent(255, 0, 0),
              "pure red is shown and saved exactly as picked, 255,0,0")
        spin(0.2)
        render(face, shots + "/face-red.png")
        wheel.pickColor(Accent(10, 20, 90), true)
        func saved() -> [Double]? {
            UserDefaults(suiteName: ProcessInfo.processInfo.environment["BKP_FACE_SUITE"] ?? "")?.array(forKey: FaceSettings.key) as? [Double]
        }
        check(settings.accent.contrast(with: .lcd) >= 6.99 && saved() == [10, 20, 90]
              && PluginFace.state(face.model, settings: settings).wheelColor == Accent(10, 20, 90),
              "dark blue is shown lifted, saved and on the wheel as picked: shown \(settings.accent.described)")
        wheel.pickColor(.amber, true)
        check(settings.accent == .amber && stored() == .amber, "Reset to Amber")
        wheel.color()
        check(PluginFace.state(face.model, settings: settings).wheelColor == nil && logText(logDir).contains("COLOR wheel closed"), "COLOR closes the wheel")
        spin(0.2)
        let w3 = offscreen(NSView())

        // ---- 3. SEND AUTO-TUNE to a temp path
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("bk-face-\(UUID().uuidString)")
        let handoff = tmp.appendingPathComponent("Temp/Auto-Key.handoff")
        face.model.autoTuneURL = handoff
        face.model.sendAutoTune()
        let text = (try? String(contentsOf: handoff, encoding: .utf8)) ?? ""
        check(text == AutoTuneSend.contents(pitchClass: 0, minor: false, referencePitch: AutoTuneButton.referencePitch()),
              "hand-off holds C major, byte for byte")
        check(face.model.line?.kind == .ok && (face.model.line?.text.contains("Auto-Tune ← C") ?? false), "Auto-Tune line: \(face.model.line?.text ?? "nil")")
        check(logText(logDir).contains("SEND AUTO-TUNE C: wrote"), "Auto-Tune send logged")
        let none = AutoTuneButton.send(token: token, key: nil, to: handoff)
        check(!none.ok && none.line == "No key yet.", "no key refused")
        try? FileManager.default.removeItem(at: tmp)

        // ---- 4. SEND BPM against a fake app
        final class FakeApp {
            var installed = true, running = true, answersPing = true
            var answer: ((PluginSend.Request) -> PluginSend.Reply?)?
            var downloadAnswer: ((PluginDownload.Request) -> [PluginDownload.Reply])?
            var downloadsSeen: [PluginDownload.Request] = []
            var hostName = "Live", hostID = "com.ableton.live"
            var onSend: ((PluginSend.Request) -> Void)?
            var handlers: [Notification.Name: [([AnyHashable: Any]?) -> Void]] = [:]
            var launched = false
            var requests = 0
            var announceAfter: Double?
            func announce() { handlers[Notification.Name("com.jshriver.beatkey.reading")]?.forEach { $0(["source": "none", "songID": ""]) } }
            var env: AppHandoff.Env {
                var e = AppHandoff.Env.live
                e.appURL = { self.installed ? URL(fileURLWithPath: "/Applications/Beat Key.app") : nil }
                e.appRunning = { self.running }
                e.launch = { _, done in
                    self.launched = true
                    self.running = true
                    DispatchQueue.main.async {
                        if self.answersPing { self.announce() }
                        done(nil)
                    }
                }
                e.post = { name, info in
                    DispatchQueue.main.async {
                        if name.rawValue == "com.jshriver.beatkey.request" {
                            self.requests += 1
                            if let after = self.announceAfter {
                                DispatchQueue.main.asyncAfter(deadline: .now() + after) { self.announce() }
                            } else if self.running, self.answersPing {
                                self.announce()
                            }
                        }
                        if name == PluginDownload.requestName, let r = PluginDownload.Request.decode(info).request {
                            self.downloadsSeen.append(r)
                            for reply in self.downloadAnswer?(r) ?? [] { self.handlers[PluginDownload.replyName]?.forEach { $0(reply.userInfo) } }
                        }
                        if name == PluginSend.sendName, let r = PluginSend.Request.decode(info).request {
                            self.onSend?(r)
                            if let reply = self.answer?(r) { self.handlers[PluginSend.sentName]?.forEach { $0(reply.userInfo) } }
                        }
                    }
                }
                e.observe = { name, h in self.handlers[name, default: []].append(h); return NSObject() }
                e.unobserve = { _ in }
                e.sandboxed = { false }
                e.host = { (self.hostID, self.hostName, 4242) }
                e.pluginTimeout = 0.6
                e.launchWait = 0.8
                e.pingWait = 0.4
                e.readBackWait = 0.5
                return e
            }
        }
        func runSend(_ app: FakeApp) -> FaceLine? {
            face.model.appEnv = app.env
            face.model.sendBPM()
            spin(4) { !face.model.sendingBPM }
            return face.model.line
        }
        func appLog() -> [String] {
            ((try? String(contentsOfFile: logDir + "/beatkey.log", encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        }
        func count(_ needle: String, in text: String) -> Int { text.components(separatedBy: needle).count - 1 }
        // a. not installed: the face's line, ONE SEND line in plugin.log, ONE beatkey.log line (app-listener)
        let a = FakeApp(); a.installed = false
        let appBefore = appLog().count, pluginBefore = logText(logDir)
        var l = runSend(a)
        check(l?.kind == .error && l?.text == "SEND BPM needs the Beat Key app." && l?.link == PluginSend.downloadURL, "not installed: \(l?.text ?? "nil")")
        let aLines = Array(appLog().dropFirst(appBefore))
        check(aLines.count == 1 && aLines[0].contains("[plugin host=\(a.hostName)] app-listener: SEND BPM") && aLines[0].contains("is not installed"),
              "SEND BPM failure: one beatkey.log line \(aLines)")
        let aPlugin = String(logText(logDir).dropFirst(pluginBefore.count))
        check(count("is not installed", in: aPlugin) == 1, "SEND BPM failure: one plugin.log line, not \(count("is not installed", in: aPlugin)): \(aPlugin)")
        // b. answers ok, host tempo moves: the read-back line
        let b = FakeApp()
        var sentBPM = 0.0, sentHost = ""
        b.onSend = { r in sentBPM = r.bpm; sentHost = r.hostBundleID; bkp_set_host_tempo(p, r.bpm) }
        b.answer = { r in PluginSend.Reply(requestID: r.requestID, ok: true, message: "Ableton Live: tempo set to \(PluginSend.bpmText(r.bpm))") }
        l = runSend(b)
        check(abs(sentBPM - (s.bpm ?? -1)) < 1e-9 && sentHost == "com.ableton.live", "the BPM in use went out with the host's id")
        check(l?.kind == .ok && l?.text == "Session tempo \(PluginSend.bpmText(sentBPM))", "read-back line: \(l?.text ?? "nil")")
        check(b.requests == 1, "a running app is asked once: \(b.requests) requests")
        check(logText(logDir).contains("SEND BPM \(PluginSend.bpmText(sentBPM)): the app:"), "BPM send logged ok")
        check(appLog().count == appBefore + 1, "a SEND BPM that worked wrote to beatkey.log")
        // c. answers ok but the host tempo does not move
        bkp_set_host_tempo(p, 100)
        let c = FakeApp()
        c.answer = { r in PluginSend.Reply(requestID: r.requestID, ok: true, message: "sent") }
        l = runSend(c)
        check(l?.kind == .error && l?.text == "Session still 100.00", "still line: \(l?.text ?? "nil")")
        // d. the app says no
        let d = FakeApp()
        d.answer = { r in PluginSend.Reply(requestID: r.requestID, ok: false, message: "Allow Accessibility for Beat Key.") }
        l = runSend(d)
        check(l?.kind == .error && l?.text == "Allow Accessibility for Beat Key.", "app refusal shown: \(l?.text ?? "nil")")
        // e. the app never answers the send
        let e = FakeApp()
        l = runSend(e)
        check(l?.kind == .error && (l?.text.hasPrefix("Beat Key app didn't answer") ?? false), "timeout line: \(l?.text ?? "nil")")
        check(logText(logDir).contains("no answer from the Beat Key app"), "timeout logged")
        // f. not running: launched, never listens
        let f = FakeApp(); f.running = false; f.answersPing = false
        l = runSend(f)
        check(f.launched && l?.text == "Beat Key didn't start listening.", "launch, no listener: \(l?.text ?? "nil")")
        // g. not running: launched, listens, answers
        let g = FakeApp(); g.running = false
        g.onSend = { r in bkp_set_host_tempo(p, r.bpm) }
        g.answer = { r in PluginSend.Reply(requestID: r.requestID, ok: true, message: "ok") }
        l = runSend(g)
        check(g.launched && l?.kind == .ok, "launched then sent: \(l?.text ?? "nil")")
        check(g.requests == 0, "an app that was opened is not asked, it announces itself: \(g.requests) requests")
        let ready = FakeApp(); ready.answersPing = false; ready.announceAfter = 0.2
        ready.onSend = { r in bkp_set_host_tempo(p, r.bpm) }
        ready.answer = { r in PluginSend.Reply(requestID: r.requestID, ok: true, message: "ok") }
        let anywayBefore = logText(logDir).components(separatedBy: "sending anyway").count
        l = runSend(ready)
        check(l?.kind == .ok && ready.requests == 1, "a running app that announces itself late is sent to once it does: \(l?.text ?? "nil"), \(ready.requests) requests")
        check(logText(logDir).components(separatedBy: "sending anyway").count == anywayBefore, "the announcement ended the wait, not the timeout")
        let deafApp = FakeApp(); deafApp.answersPing = false
        deafApp.answer = { r in PluginSend.Reply(requestID: r.requestID, ok: true, message: "ok") }
        deafApp.onSend = { r in bkp_set_host_tempo(p, r.bpm) }
        var qenv = deafApp.env
        qenv.pingWait = 1.6
        face.model.appEnv = qenv
        face.model.sendBPM()
        spin(6) { !face.model.sendingBPM }
        check(deafApp.requests == 1 && face.model.line?.kind == .ok, "a quiet app is not asked again while the wait runs: \(deafApp.requests) requests, \(face.model.line?.text ?? "nil")")
        // a failed line, drawn
        _ = runSend(e)
        spin(0.2)
        render(face, shots + "/face-send-failed.png")

        do {
            let app = FakeApp()
            var sent: [PluginChord.Message] = []
            var env = app.env
            env.post = { name, info in if name == PluginChord.name, let m = PluginChord.Message.decode(info).message { sent.append(m) } }
            face.model.appEnv = env
            let actions = PluginFace.actions(face.model, settings: FaceSettings.shared)
            let chord = Harmony.diatonic("C", quality: .triad)[0]
            let p = FaceSettings.shared.harmony
            check(actions.chordFile(chord, nil) != nil, "the plug-in still writes the .mid")
            check(sent.isEmpty, "nothing is sent while the drag is still held: \(sent)")
            actions.chordEnded(chord, .cancelled)
            actions.chordEnded(chord, .ownWindow)
            check(sent.isEmpty, "a cancelled drag or a drop back on the plug-in sends nothing: \(sent)")
            actions.chordEnded(chord, .dropped(CGPoint(x: 640, y: 480)))
            check(sent == [PluginChord.Message(move: .dropped, notes: chord.notes(p.voicing), bars: p.bars, at: CGPoint(x: 640, y: 480))],
                  "a dropped chord reaches the app with its drop point: \(sent)")
            let copied = PluginChord.Message(move: .copied, notes: [60, 64, 67], bars: 2, clipboard: 9)
            ChordSend.post(copied, token: token, env: env)
            check(sent.last == copied, "a copied chord reaches the app: \(sent)")
            app.running = false
            actions.chordEnded(chord, .dropped(CGPoint(x: 640, y: 480)))
            check(actions.chordFile(chord, nil) != nil && sent.count == 2, "with no app the .mid is written and nothing is sent")
        }

        do {
            let app = FakeApp()
            var endings: [String] = []
            var env = app.env
            env.post = { name, info in if name == PluginRender.name, let s = PluginRender.decode(info).suffix { endings.append(s) } }
            check(RenderSend.post("120C", env: env) == .posted && endings == ["120C"], "a render's clip name ending reaches the app: \(endings)")
            check(RenderSend.post("", env: env) == .noSuffix && endings.count == 1, "a render with no ending tells the app nothing")
            app.running = false
            check(RenderSend.post("120C", env: env) == .appClosed && endings.count == 1, "with no app the render says so and sends nothing")
        }

        // ---- 5b. DOWNLOAD (overnight plan §4-§6) against the fake app
        func errLog() -> [String] {
            ((try? String(contentsOfFile: logDir + "/beatkey.log", encoding: .utf8)) ?? "")
                .split(separator: "\n").map(String.init)
        }
        let link = "https://www.youtube.com/watch?v=abc123"
        // Pro Tools: DOWNLOAD opens the menu, nothing pre-selected, nothing sent until a pick
        let pt = FakeApp(); pt.hostName = "Pro Tools"; pt.hostID = "com.avid.ProTools"
        pt.downloadAnswer = { r in [PluginDownload.Reply.progress(r.requestID, "Downloading…"),
                                    PluginDownload.Reply(requestID: r.requestID, final: true, ok: true,
                                                         message: "In Pro Tools: Beat (140 BPM, Cm).", path: "/tmp/Beat (140 BPM, Cm).wav",
                                                         imported: true, bpm: "140.00", key: "Cm")] }
        face.model.appEnv = pt.env
        face.model.url = link
        face.model.downloadPressed()
        spin(0.2)
        check(face.model.downloadMenuOpen && pt.downloadsSeen.isEmpty, "Pro Tools: the menu opens, nothing sent")
        let menuState = PluginFace.state(face.model, settings: settings)
        check(menuState.downloadMenu?.canImport == true && menuState.downloadMenu?.placements == DownloadPlacement.all,
              "the menu lists every placement")
        render(face, shots + "/face-download-menu.png")
        settings.advanced = true
        spin(0.4)
        render(face, shots + "/face-advanced-download-menu.png")
        settings.advanced = wasAdvanced
        spin(0.4)
        let cursor = DownloadPlacement(destination: .newTrack, location: .selection)
        face.model.startDownload(cursor)
        spin(3) { !face.model.downloading }
        check(pt.downloadsSeen.first?.placement == cursor && pt.downloadsSeen.first?.url == link && pt.downloadsSeen.first?.hostName == "Pro Tools",
              "the pick went out with the link and the host")
        check(face.model.line?.kind == .ok && face.model.line?.text == "In Pro Tools: Beat (140 BPM, Cm).", "imported line: \(face.model.line?.text ?? "nil")")
        check(settings.placements.picks.first == cursor, "the pick is history now (listed, never pre-selected)")
        check(!face.model.downloadMenuOpen && PluginFace.state(face.model, settings: settings).downloadMenu == nil, "menu closed after the pick")
        // not installed: one line on the face, one beatkey.log line tagged plugin + the host, source app-listener
        let before = errLog().count, niPlugin = logText(logDir)
        let ni = FakeApp(); ni.installed = false; ni.hostName = "Pro Tools"; ni.hostID = "com.avid.ProTools"
        face.model.appEnv = ni.env
        face.model.url = link
        face.model.startDownload(nil)
        spin(2) { !face.model.downloading }
        var lines = Array(errLog().dropFirst(before))
        check(face.model.line?.text == "DOWNLOAD needs the Beat Key app.", "not installed line: \(face.model.line?.text ?? "nil")")
        check(lines.count == 1 && lines[0].contains("[plugin host=Pro Tools] app-listener: download hand-off failed"), "not installed: one log line \(lines)")
        let niLines = String(logText(logDir).dropFirst(niPlugin.count))
        check(count("DOWNLOAD needs the Beat Key app.", in: niLines) + count("is not installed", in: niLines) == 1,
              "not installed: one plugin.log line for the one failure: \(niLines)")
        // the app never answers: the quiet timeout, one log line
        let before2 = errLog().count
        let mute = FakeApp(); mute.hostName = "Logic Pro"; mute.hostID = "com.apple.logic10"
        var gotDone = false
        DownloadSend(token: token, url: link, placement: nil, env: mute.env, quiet: 0.5, progress: { _ in },
                     done: { r in gotDone = true; check(!r.ok && r.message.hasPrefix("Beat Key app didn't answer"), "quiet timeout: \(r.message)") }).start()
        spin(3) { gotDone }
        lines = Array(errLog().dropFirst(before2))
        check(gotDone && lines.count == 1 && lines[0].contains("[plugin host=Logic Pro] app-listener:"), "silent app: one log line \(lines)")
        // not Pro Tools: no menu, saved and shown in Finder by the app
        let lv = FakeApp()
        lv.downloadAnswer = { r in [PluginDownload.Reply(requestID: r.requestID, final: true, ok: true, message: "Saved: Beat.wav (shown in Finder).",
                                                         path: "/tmp/Beat.wav")] }
        face.model.appEnv = lv.env
        face.model.url = link
        face.model.downloadPressed()
        spin(3) { !face.model.downloading && !lv.downloadsSeen.isEmpty }
        check(!face.model.downloadMenuOpen && lv.downloadsSeen.first?.placement == nil, "Live: no menu, save only")
        // plugin F5: DOWNLOAD and SEND BPM share one hand-off (AppHandoff): the same launch-then-ping and the same
        // sandbox refusal, whichever button pressed it
        let off = FakeApp(); off.running = false
        off.downloadAnswer = { r in [PluginDownload.Reply(requestID: r.requestID, final: true, ok: true, message: "Saved: Beat.wav (shown in Finder).",
                                                          path: "/tmp/Beat.wav")] }
        var offDone: PluginDownload.Reply?
        DownloadSend(token: token, url: link, placement: nil, env: off.env, progress: { _ in }, done: { offDone = $0 }).start()
        spin(3) { offDone != nil }
        check(off.launched && offDone?.ok == true && off.downloadsSeen.count == 1, "DOWNLOAD: the app is opened, then the link goes out once")
        let boxed = FakeApp()
        var boxedEnv = boxed.env
        boxedEnv.sandboxed = { true }
        var boxedDown: PluginDownload.Reply?, boxedBPM: SendResult?
        DownloadSend(token: token, url: link, placement: nil, env: boxedEnv, progress: { _ in }, done: { boxedDown = $0 }).start()
        BPMSend(token: token, bpm: 120, hostTempo: { nil }, env: boxedEnv, progress: { _ in }, done: { boxedBPM = $0 }).start()
        check(boxedDown?.ok == false && boxedDown?.message == "Sandboxed host: DOWNLOAD can't reach the Beat Key app.", "sandboxed DOWNLOAD: \(boxedDown?.message ?? "nil")")
        check(boxedBPM?.ok == false && boxedBPM?.line == "Sandboxed host: SEND BPM can't reach the Beat Key app.", "sandboxed SEND BPM: \(boxedBPM?.line ?? "nil")")
        check(boxed.downloadsSeen.isEmpty && !boxed.launched, "a sandboxed host sends nothing and opens nothing")
        func reply(_ r: PluginDownload.Request, ok: Bool = true, reading: PluginReading? = nil, message: String = "Read beat.wav.") -> [PluginDownload.Reply] {
            [PluginDownload.Reply(requestID: r.requestID, final: true, ok: ok, message: message, path: r.path, reading: reading)]
        }
        let given = PluginReading(name: "beat.wav", keys: ["Ebm", "F#", "C"], percents: [81, 12, 4], bpm: 93, bpmExact: 93.02, tuningCents: 4, chroma: nil)
        let audio = FileManager.default.temporaryDirectory.appendingPathComponent("bk-face-\(UUID().uuidString).wav")
        FileManager.default.createFile(atPath: audio.path, contents: Data([0]))
        let im = FakeApp(); im.hostName = "Logic Pro"; im.hostID = "com.apple.logic10"
        im.downloadAnswer = { reply($0, reading: given) }
        func importAudio(_ app: FakeApp, _ pick: URL?) {
            face.model.appEnv = app.env
            face.model.pickAudio = { $0(pick) }
            PluginFace.actions(face.model, settings: settings).importAudio()
            spin(4) { !face.model.reading }
        }
        let quiet = errLog().count
        importAudio(im, nil)
        check(im.downloadsSeen.isEmpty && !face.model.reading, "IMPORT AUDIO cancelled: nothing sent")
        importAudio(im, audio)
        check(im.downloadsSeen.first?.kind == .importAudio && im.downloadsSeen.first?.path == audio.path, "the file went to the app: \(im.downloadsSeen)")
        check(settle { face.model.state.file == "beat.wav" }, "the imported reading reached the face without a refresh")
        check(face.model.state.key == "D#m" || face.model.state.key == "Ebm", "IMPORT AUDIO: key \(face.model.state.key ?? "nil")")
        check(face.model.state.bpm.map { abs($0 - 93.02) < 0.001 } ?? false, "IMPORT AUDIO: BPM \(face.model.state.bpm.map { "\($0)" } ?? "nil")")
        check(face.model.state.file == "beat.wav" && face.model.line?.kind == .ok, "IMPORT AUDIO: from \(face.model.state.file ?? "nil"), line \(face.model.line?.text ?? "nil")")
        let shown = PluginFace.state(face.model, settings: settings)
        check(shown.options?.live?.source == "BEAT.WAV" && shown.source == "beat.wav" && !shown.listening, "the face says where the reading came from: \(shown.source)")
        check(errLog().count == quiet, "an import that worked wrote to beatkey.log")
        check(!shown.canAnalyzeSelection, "Logic can't give its selection: no button")
        render(face, shots + "/face-imported.png")
        face.model.appEnv = pt.env
        check(PluginFace.state(face.model, settings: settings).canAnalyzeSelection, "Pro Tools: the ANALYZE SELECTION button shows")
        check(FaceSurface.plugin.showsImportAudio && !FaceSurface.app.showsImportAudio, "IMPORT AUDIO shows in a plug-in only")
        var song = bk_snapshot()
        bkp_snapshot(p, &song)
        check(song.has_reading == 1 && song.reading.has_bpm == 1, "a song with a key and a BPM before New Song")
        face.model.newSong()
        check(settle { face.model.state.file == nil } && face.model.state.key != "Ebm", "NEW SONG goes back to listening")

        let sel = FakeApp(); sel.hostName = "Pro Tools"; sel.hostID = "com.avid.ProTools"
        sel.downloadAnswer = { reply($0, reading: given) }
        face.model.appEnv = sel.env
        PluginFace.actions(face.model, settings: settings).analyzeSelection()
        spin(4) { !face.model.reading }
        check(settle { face.model.state.file == "beat.wav" }, "the selection's reading reached the face")
        check(sel.downloadsSeen.first?.kind == .analyzeSelection && face.model.state.file == "beat.wav", "ANALYZE SELECTION: \(sel.downloadsSeen)")
        sel.downloadAnswer = { reply($0, ok: false, message: "Select a clip in the Pro Tools Edit window first.") }
        face.model.analyzeSelection()
        spin(4) { !face.model.reading }
        check(face.model.line?.kind == .error && face.model.line?.text == "Select a clip in the Pro Tools Edit window first.", "nothing selected: \(face.model.line?.text ?? "nil")")
        check(face.model.state.file == "beat.wav" && errLog().count == quiet, "a refusal keeps the reading; the app logged it")
        face.model.newSong()

        let drums = PluginReading(name: "drums.wav", keys: [], percents: [], bpm: 90, bpmExact: nil, tuningCents: nil, chroma: nil)
        check(drums.give(to: token, how: "IMPORT AUDIO"), "the instance refused a tempo with no key")
        check(settle { face.model.state.file == "drums.wav" }, "a reading with no key reached the face")
        let toneless = face.model.state
        check(toneless.key == nil && PluginFace.result(toneless)?.keys.isEmpty == true && toneless.bpm.map { abs($0 - 90) < 0.001 } == true,
              "a sound with nothing tonal: key \(toneless.key ?? "none"), BPM \(toneless.bpm.map { "\($0)" } ?? "nil")")
        face.model.newSong()

        func oneLine(_ what: String, _ source: String, _ text: String, _ run: () -> Void) {
            let n = errLog().count
            run()
            spin(4) { !face.model.reading }
            let new = Array(errLog().dropFirst(n))
            check(face.model.line?.kind == .error && face.model.line?.text == text, "\(what): \(face.model.line?.text ?? "nil")")
            check(new.count == 1 && new[0].contains("] \(source): "), "\(what): one beatkey.log line \(new)")
        }
        ni.hostName = "Logic Pro"
        oneLine("import, no app", "app-listener", "IMPORT AUDIO needs the Beat Key app.") { importAudio(ni, audio) }
        oneLine("import, not audio", "import-audio", "Beat Key can't read that kind of file.") { importAudio(im, URL(fileURLWithPath: "/etc/hosts")) }
        im.downloadAnswer = { reply($0) }
        oneLine("import, no reading in the answer", "import-audio", "Beat Key app sent no reading. Update it?") { importAudio(im, audio) }
        var junk1 = given
        junk1.keys[0] = "H"
        im.downloadAnswer = { reply($0, reading: junk1) }
        oneLine("import, a bad reading", "import-audio", "Couldn't show that reading. Report sends the log.") { importAudio(im, audio) }
        oneLine("selection in Logic", "analyze-selection", "Logic Pro can't give Beat Key its selection.") { face.model.appEnv = im.env; face.model.analyzeSelection() }
        try? FileManager.default.removeItem(at: audio)

        if let path = ProcessInfo.processInfo.environment["BKP_IMPORT_FILES"], let suffix = ProcessInfo.processInfo.environment["BKP_IMPORT_WIRE"] {
            func wireName(_ n: Notification.Name) -> Notification.Name { .init(n.rawValue + "." + suffix) }
            for entry in path.split(separator: ";") {
                let parts = entry.split(separator: "=").map(String.init)
                var env = AppHandoff.Env.live
                let live = AppHandoff.Env.live
                var heard: (([AnyHashable: Any]?) -> Void)?
                env.appURL = { URL(fileURLWithPath: "/Applications/Beat Key.app") }
                env.appRunning = { true }
                env.sandboxed = { false }
                env.launch = { _, _ in check(false, "the proof opened an app") }
                env.observe = { n, h in
                    if n == AppHandoff.readingName { heard = h; return NSObject() }
                    return live.observe(wireName(n), h)
                }
                env.post = { n, i in
                    if n == AppHandoff.requestName { DispatchQueue.main.async { heard?(nil) } } else { live.post(wireName(n), i) }
                }
                face.model.appEnv = env
                face.model.pickAudio = { $0(URL(fileURLWithPath: parts[0])) }
                face.model.importAudio()
                spin(90) { !face.model.reading }
                spin(1) { face.model.state.file == URL(fileURLWithPath: parts[0]).lastPathComponent }
                let got = face.model.state
                print("IMPORT PROOF \(got.file ?? "nil"): key \(got.key ?? "nil"), BPM \(got.bpmText ?? "nil"), line \(face.model.line?.text ?? "nil")")
                let bpm = Double(parts[1].split(separator: ",")[0]) ?? -1, key = String(parts[1].split(separator: ",")[1])
                check(got.key == key && got.bpm.map { abs($0 - bpm) < 0.1 } ?? false, "import proof \(parts[0]): want \(bpm) \(key)")
                face.model.newSong()
            }
        }

        // a face that cannot load: one line
        let before3 = errLog().count
        check(bkp_view_create(0) == nil, "no token: no face")
        lines = Array(errLog().dropFirst(before3))
        check(lines.count == 1 && lines[0].contains("face-load: no face"), "face load failure logged once \(lines)")

        // ---- 6. the MIDI variant
        // the table the C side gets is the app's chord strip: degree I, triad, root position, for every core key
        let table = MidiOut.table()
        check(table.count == 24, "24 chords")
        for (k, name) in MidiOut.coreKeys.enumerated() {
            let strip = Harmony.diatonic(name, quality: .triad).first?.notes(.root) ?? []
            check(strip.count == 3 && table[k] == strip, "chord for \(name): \(table[k]) vs the strip's \(strip)")
            check(Int(name.withCString { bk_key_index($0) }) == k, "core key \(k) is \(name)")
        }
        check(table[0] == [48, 52, 55] && table[Int("Am".withCString { bk_key_index($0) })] == [57, 60, 64] &&
              table[Int("F#m".withCString { bk_key_index($0) })] == [54, 57, 61] && table[Int("B".withCString { bk_key_index($0) })] == [59, 63, 66],
              "C, Am, F#m, B chords")
        check(KeyNotes.velocity == 96 && KeyNotes.velocity == MidiExport.defaultVelocity, "velocity is the chord clips' 96")
        var mcfg = bkp_config()
        let pm: OpaquePointer? = "VST3-MIDI".withCString { f in weights.withCString { w in "test.face".withCString { h in
            mcfg.format = f; mcfg.weights_path = w; mcfg.host = h; mcfg.bundle_id = nil
            return bkp_create(&mcfg)
        } } }
        guard let pm else { print("FAIL no MIDI instance"); exit(1) }
        check(bkp_view_midi_enable(pm) == 0 && bkp_midi(pm) == 1, "bkp_view_midi_enable through the face's table")
        check(logText(logDir).contains("MIDI variant: the key in use goes out as notes on channel 1 (3 a chord, velocity 96; C = 48 52 55, Cm = 48 51 55)"),
              "enable logged with the real table")
        check(bkp_prepare(pm, 44100) == 0, "MIDI instance prepare")
        let mtoken = bkp_view_register(pm)
        var ev = [bkp_midi_event](repeating: bkp_midi_event(), count: Int(BKP_MIDI_EVENTS))
        func midiBlock(_ takes: Int32) -> [bkp_midi_event] {
            let n = Int(bkp_midi_process(pm, takes, &ev))
            return Array(ev.prefix(n))
        }
        let mface = FaceHostView(token: mtoken)
        let w4 = offscreen(mface)
        mface.model.start()
        check(mface.model.state.midi && mface.model.state.midiRoute == 0 && MidiOut.line(mface.model.state) == nil, "MIDI face before audio")
        check(MidiOut.write(token: mtoken, state: mface.model.state, in: tmp) == nil && logText(logDir).contains("MIDI DRAG REFUSED: no key or BPM yet"),
              "drag refused with nothing to write")
        _ = midiBlock(0)
        check(settle { mface.model.state.midiRoute == 2 }, "the route from the audio thread reached the face")
        check(mface.model.state.midiRoute == 2 && MidiOut.line(mface.model.state)?.text == "No MIDI out in this host. Drag .MID.", "no-MIDI host line")
        check(logText(logDir).contains("MIDI out: the host gives Beat Key no MIDI output"), "no-MIDI route logged")
        mface.model.togglePin("Am")
        check(settle { mface.model.state.pin == "Am" }, "the MIDI face's pin")
        let on = midiBlock(1)
        check(on.count == 3 && on.map { Int($0.note) } == KeyNotes.triad("Am") && on.allSatisfy { $0.status == 0x90 && $0.velocity == 96 },
              "Am chord on: \(on.map { $0.note })")
        check(settle { mface.model.state.midiSounding == "Am" }, "the chord from the audio thread reached the face")
        check(mface.model.state.midiSounding == "Am" && MidiOut.line(mface.model.state)?.text == "MIDI out: Am chord", "MIDI line: \(MidiOut.line(mface.model.state)?.text ?? "nil")")
        check(MidiOut.noteNames("Am") == "A C E" && MidiOut.noteNames("Ebm") == "E♭ G♭ B♭", "note names")
        bkp_set_host_tempo(pm, 120)
        spin(0.3)
        render(mface, shots + "/face-midi.png")
        // the drag-out file: MidiExport's bytes for the key in use (no BPM read yet: key only)
        if let url = MidiOut.write(token: mtoken, state: mface.model.state, in: tmp) {
            let bytes = (try? Data(contentsOf: url)) ?? Data()
            check(url.lastPathComponent == "Beat Key (Am).mid", "drag file name \(url.lastPathComponent)")
            check(bytes == MidiExport.data(bpm: nil, key: "Am", trackName: "Beat Key"), "drag file is MidiExport's bytes")
            check(logText(logDir).contains("MIDI DRAG: wrote \(url.path)"), "drag logged")
        } else { check(false, "drag file not written") }
        check(FaceState.read(token).bpm == nil && FaceState.read(token).key == nil, "New Song left the old song's key or BPM")
        check(bkp_set_reading(p, &song.reading, "song.wav", "a file") == 0, "a reading with a BPM")
        var withBPM = FaceState.read(token)
        withBPM.midi = true
        if let url = MidiOut.write(token: token, state: withBPM, in: tmp), let bpm = withBPM.bpm {
            let bytes = (try? Data(contentsOf: url)) ?? Data()
            check(bytes == MidiExport.data(bpm: bpm, key: withBPM.key, trackName: "Beat Key"), "tempo + key file is MidiExport's bytes")
            check(bytes.range(of: Data([0xFF, 0x51, 0x03])) != nil && bytes.range(of: Data([0xFF, 0x59, 0x02])) != nil, "tempo and key-signature events present")
            check(url.lastPathComponent == MidiExport.suggestedName(track: "Beat Key", bpm: withBPM.bpmText, key: withBPM.key), "name with BPM")
        } else { check(false, "tempo + key drag file not written") }
        try? FileManager.default.removeItem(at: tmp)
        check(FaceState.read(token).midi == false, "the plain instance is not MIDI")
        bkp_view_unregister(mtoken)
        mface.model.stop()
        bkp_destroy(pm)
        check(logText(logDir).contains("MIDI: 1 chord changes sent"), "MIDI close line")
        _ = w4

        // ---- 7. failures into beatkey.log: each one line, its source, from C (the failure hook bkp_view.c
        //         installs at load) and from Swift (SEND AUTO-TUNE, MIDI drag)
        for src in [BKP_FAIL_ANALYSIS, BKP_FAIL_AUDIOSUITE, BKP_FAIL_STATE, BKP_FAIL_MIDI] {
            check(PluginErrorLog.Source(rawValue: src) != nil, "C failure source '\(src)' has no PluginErrorLog.Source")
        }
        func newAppLines(_ since: Int) -> [String] { Array(appLog().dropFirst(since)) }
        var since = appLog().count
        let junk = [UInt8](repeating: 7, count: 20)
        check(bkp_state_load(p, junk, junk.count, nil, 0) == -1, "junk state accepted")
        var fl = newAppLines(since)
        check(fl.count == 1 && fl[0].contains("] state-restore: ") && fl[0].contains("REFUSED: the session's saved state (20 bytes)"),
              "C state refusal: one beatkey.log line \(fl)")
        let blocker = FileManager.default.temporaryDirectory.appendingPathComponent("bk-face-blocker-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: blocker.path, contents: Data())
        since = appLog().count
        let atFail = AutoTuneButton.send(token: token, key: "C", to: blocker.appendingPathComponent("sub/Auto-Key.handoff"))
        fl = newAppLines(since)
        check(!atFail.ok && fl.count == 1 && fl[0].contains("] autotune-send: SEND AUTO-TUNE C failed"), "Auto-Tune failure: one beatkey.log line \(fl)")
        // the line carries the writer's real reason (the path and the OS's words), not a pointer to another log
        check(fl.count == 1 && fl[0].contains("could not write \(blocker.path)/sub/Auto-Key.handoff: ") && !fl[0].contains("reason is in plugin.log"),
              "Auto-Tune failure line names why: \(fl)")
        since = appLog().count
        check(MidiOut.write(token: token, state: withBPM, in: blocker.appendingPathComponent("sub")) == nil, "drag wrote under a file")
        fl = newAppLines(since)
        check(fl.count == 1 && fl[0].contains("] midi-drag: MIDI drag failed"), "MIDI drag failure: one beatkey.log line \(fl)")
        try? FileManager.default.removeItem(at: blocker)

        var quietBefore = false, wentQuiet = false
        for _ in 0..<20 {
            let before = bkp_changes(p), woken = face.model.woken, shown = face.model.shown
            let w = mainWakes(during: 1.0)
            let quiet = bkp_changes(p) == before
            if quiet && quietBefore {
                wentQuiet = true
                print("idle face, nothing changing for 1 s: face woken \(face.model.woken - woken) times, \(w) main-thread wakes in all (AppKit's own included)")
                check(face.model.woken == woken && face.model.shown == shown,
                      "an idle face was woken \(face.model.woken - woken) times and showed \(face.model.shown - shown) changes in 1 s")
                break
            }
            quietBefore = quiet
        }
        check(wentQuiet, "the instance never went quiet for 2 s")
        bkp_set_bypass(p, 1)
        check(settle { face.model.state.bypass }, "bypass reached the face without a refresh")
        bkp_set_bypass(p, 0)
        check(settle { !face.model.state.bypass }, "bypass off reached the face")
        bkp_set_host_tempo(p, 133)
        check(settle { face.model.state.hostTempo == 133 }, "the host tempo reached the face")
        bkp_set_host_tempo(p, 120)
        check(settle { face.model.state.hostTempo == 120 }, "the host tempo back")
        let lateMark = logText(logDir).count
        bkp_set_bypass(p, 1)
        usleep(700_000)
        check(settle { face.model.state.bypass && String(logText(logDir).dropFirst(lateMark)).contains("ERROR face: a change reached the face") },
              "a change held up on the main thread is logged as late")
        bkp_set_bypass(p, 0)
        check(settle { !face.model.state.bypass }, "bypass off after the late one")
        do {
            let gone = FaceHostView(token: token)
            let wg = offscreen(gone)
            gone.model.start()
            check(gone.model.following, "a second face follows too")
            wg.contentView = nil
            check(!gone.model.following && logText(logDir).contains("face: stopped following the instance"), "a face taken out of its window stops following")
        }

        // ---- closed instance: the face says so and never touches it
        bkp_view_unregister(token)
        check(settle { !face.model.state.alive }, "closing the instance reached the face")
        check(!face.model.state.alive && face.model.statusText.0 == "This instance is closed.", "closed after unregister")
        face.model.stop()
        bkp_destroy(p)
        _ = (w1, w2, w3)
        print("face_test: \(checks - failures)/\(checks) checks passed")
        exit(failures == 0 ? 0 : 1)
    }
}
