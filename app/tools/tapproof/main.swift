import CoreAudio
import Foundation

final class Meter {
    private let lock = NSLock()
    private var peak: Float = 0
    private var crossings = 0
    private var frames = 0
    private var callbacks = 0
    private var last: Float = 0
    private var rate = 0.0

    func add(_ list: UnsafeMutableAudioBufferListPointer, _ r: Double) {
        let mono = PCM.mono(list)
        lock.lock(); defer { lock.unlock() }
        rate = r
        callbacks += 1
        frames += mono.count
        for s in mono {
            peak = max(peak, abs(s))
            if last < 0, s >= 0 { crossings += 1 }
            last = s
        }
    }

    func clear() { _ = take() }

    func take() -> (db: Double, hz: Double, callbacks: Int) {
        lock.lock(); defer { lock.unlock() }
        let out = (peak > 0 ? 20 * log10(Double(peak)) : -Double.infinity,
                   frames > 0 ? Double(crossings) * rate / Double(frames) : 0, callbacks)
        peak = 0; crossings = 0; frames = 0; callbacks = 0
        return out
    }
}

let logURL = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : NSTemporaryDirectory() + "tapproof.log")
let watchedApp = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : nil
var text = ""
var failed = false

func say(_ line: String) {
    text += line + "\n"
    print(line)
    do { try text.write(to: logURL, atomically: true, encoding: .utf8) }
    catch { print("ERROR write \(logURL.path): \(error)") }
}

func verdict(_ ok: Bool, _ line: String) {
    if !ok { failed = true }
    say((ok ? "PASS " : "FAIL ") + line)
}

func processObject(_ pid: pid_t) -> AudioObjectID? {
    for _ in 0..<30 {
        if let id = try? HAL.object(for: pid, kAudioHardwarePropertyTranslatePIDToProcessObject) { return id }
        usleep(100_000)
    }
    return nil
}

func tone(seconds: Int, peak: Double) throws -> URL {
    func bytes<T: FixedWidthInteger>(_ v: T) -> Data { withUnsafeBytes(of: v.littleEndian) { Data($0) } }
    let rate = 48000
    var pcm = Data(capacity: rate * seconds * 4)
    for i in 0..<(rate * seconds) {
        let v = bytes(Int16(peak * 32767 * sin(2 * .pi * 1000 * Double(i) / Double(rate))))
        pcm.append(v); pcm.append(v)
    }
    var wav = Data("RIFF".utf8)
    wav.append(bytes(UInt32(36 + pcm.count)))
    wav.append(Data("WAVEfmt ".utf8))
    for v in [bytes(UInt32(16)), bytes(UInt16(1)), bytes(UInt16(2)), bytes(UInt32(rate)), bytes(UInt32(rate * 4)),
              bytes(UInt16(4)), bytes(UInt16(16)), Data("data".utf8), bytes(UInt32(pcm.count)), pcm] { wav.append(v) }
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tapproof-tone-minus40dB.wav")
    try wav.write(to: url)
    return url
}

func hear(_ meter: Meter, seconds: UInt32) -> (db: Double, hz: Double, callbacks: Int) {
    sleep(1)
    meter.clear()
    sleep(seconds)
    return meter.take()
}

func run() throws {
    let ledger = TapLedger(defaults: UserDefaults(suiteName: "com.jshriver.beatkey.tapproof.books")!) { say($0) }
    let hw = CoreAudioTaps()
    ledger.sweepOnce(hw)
    let queue = DispatchQueue(label: "tapproof.audio")
    let meter = Meter()

    let wav = try tone(seconds: 90, peak: 0.01)
    defer { try? FileManager.default.removeItem(at: wav) }
    let player = Process()
    player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
    player.arguments = [wav.path]
    try player.run()
    defer { if player.isRunning { player.terminate() } }
    say("tone: 1000 Hz at -40 dBFS from afplay, pid \(player.processIdentifier)")
    guard let target = processObject(player.processIdentifier) else {
        verdict(false, "Core Audio never listed afplay's process")
        return
    }

    let asked = Date()
    let rig = try TapRig(.only([target]), hardware: hw, ledger: ledger, queue: queue) { meter.add($0, $1) }
    say(String(format: "opened in %.2f s (seconds = a pop-up was answered) at %.0f Hz", Date().timeIntervalSince(asked), rig.rate))
    let on = hear(meter, seconds: 3)
    say(String(format: "tone: peak %.1f dBFS, %.1f Hz, %d callbacks", on.db, on.hz, on.callbacks))
    verdict(abs(on.hz - 1000) < 10, "the tap hears the tone at the right pitch")
    verdict((-41.0 ... -39.0).contains(on.db), "the tap hears the tone at its real level (lower: a multi-output device attenuates it)")

    try rig.retarget([])
    let none = hear(meter, seconds: 2)
    say("no process tapped: peak \(none.db) dBFS, \(none.callbacks) callbacks")
    verdict(none.db == -.infinity, "a tap of no process hears nothing")

    try rig.retarget([target])
    let again = hear(meter, seconds: 2)
    say(String(format: "process tapped again on the same tap: peak %.1f dBFS, %d callbacks", again.db, again.callbacks))
    verdict(again.db > -60, "the tap picks up a process added while it runs")

    player.terminate()
    player.waitUntilExit()
    let off = hear(meter, seconds: 2)
    say("tapped process quit: peak \(off.db) dBFS, \(off.callbacks) callbacks")
    verdict(off.db == -.infinity, "silence after the tapped process quit")

    let faults = rig.close()
    faults.forEach { say($0.logLine) }
    let left = try hw.find(rig.record)
    verdict(faults.isEmpty && left.aggregate == nil && left.tap == nil && ledger.records.isEmpty, "nothing left behind after close")

    guard let own = try hw.ownProcess() else {
        verdict(false, "own audio process not found")
        return
    }
    let all = try TapRig(.everyone(except: [own]), hardware: hw, ledger: ledger, queue: queue) { meter.add($0, $1) }
    let mac = hear(meter, seconds: 3)
    say("whole Mac: peak \(mac.db) dBFS, \(mac.callbacks) callbacks (-inf is right when nothing plays)")
    verdict(mac.callbacks > 0 && all.close().isEmpty, "whole-Mac tap opened, ran and closed")

    if let id = watchedApp {
        let ids = try HAL.objects(HAL.system, kAudioHardwarePropertyProcessObjectList)
            .filter { (try? HAL.string($0, kAudioProcessPropertyBundleID)) == id }
        say("\(id): \(ids.count) audio process(es), tapped for 15 s. LOOK: no capture marker on its windows")
        let app = try TapRig(.only(ids), hardware: hw, ledger: ledger, queue: queue) { meter.add($0, $1) }
        let heard = hear(meter, seconds: 15)
        say("\(id): peak \(heard.db) dBFS, \(heard.callbacks) callbacks")
        verdict(app.close().isEmpty, "\(id) tap opened and closed")
    }
}

do {
    try run()
} catch let f as TapFault {
    say(f.logLine)
    verdict(false, f.isPermission ? "system audio recording is not allowed for Tap Proof" : f.step)
} catch {
    failed = true
    say("ERROR tapproof: \(error)")
}
say(failed ? "RESULT: FAIL" : "RESULT: PASS")
exit(failed ? 1 : 0)
