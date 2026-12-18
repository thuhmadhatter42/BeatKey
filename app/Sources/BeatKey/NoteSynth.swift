import AVFoundation
import AudioToolbox

final class NoteSynth {
    static let shared = NoteSynth()

    static let bankURL = URL(fileURLWithPath:
        "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")
    static let noteSeconds = 0.45
    static let volume: Float = 0.7
    static let idleSeconds = 5.0

    private var engine: AVAudioEngine?
    private var sampler: AVAudioUnitSampler?
    private var sounding: [UInt8] = []
    private var release: DispatchWorkItem?
    private var idle: DispatchWorkItem?
    private var failedOnce = false
    private var loaded: KeySound?
    private var failedSounds: Set<KeySound> = []

    func play(midi: Int) { play([midi], seconds: NoteSynth.noteSeconds) }

    func play(_ notes: [Int], seconds: Double, velocity: UInt8 = 90) {
        guard let s = ensureRunning() else { return }
        syncSound(s)
        stopNotes()
        sounding = notes.map { UInt8(clamping: max(0, min(127, $0))) }
        for n in sounding { s.startNote(n, withVelocity: min(velocity, 127), onChannel: 0) }
        let rel = DispatchWorkItem { [weak self] in self?.stopNotes() }
        release = rel
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: rel)
        scheduleIdleStop(after: seconds)
    }

    private(set) var held: Set<Int> = []

    func noteOn(_ n: Int, velocity: UInt8) {
        guard let s = ensureRunning() else { return }
        syncSound(s)
        idle?.cancel(); idle = nil
        let note = max(0, min(127, n))
        s.startNote(UInt8(note), withVelocity: min(velocity, 127), onChannel: 0)
        held.insert(note)
    }

    func noteOff(_ n: Int) {
        let note = max(0, min(127, n))
        guard held.remove(note) != nil else { return }
        sampler?.stopNote(UInt8(note), onChannel: 0)
        if held.isEmpty { scheduleIdleStop(after: 0) }
    }

    private func scheduleIdleStop(after seconds: Double) {
        idle?.cancel()
        let stop = DispatchWorkItem { [weak self] in
            guard let self, self.held.isEmpty else { return }
            self.stop()
        }
        idle = stop
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + NoteSynth.idleSeconds, execute: stop)
    }

    private func stopNotes() {
        release?.cancel(); release = nil
        for n in sounding { sampler?.stopNote(n, onChannel: 0) }
        sounding = []
    }

    private func ensureRunning() -> AVAudioUnitSampler? {
        if let e = engine, e.isRunning, let s = sampler { return s }
        let e = AVAudioEngine()
        let s = AVAudioUnitSampler()
        e.attach(s)
        e.connect(s, to: e.mainMixerNode, format: nil)
        e.mainMixerNode.outputVolume = NoteSynth.volume
        loadChosenSound(into: s)
        do {
            try e.start()
        } catch {
            if !failedOnce { AppLog.log("note synth: audio engine would not start: \(error.localizedDescription)") }
            failedOnce = true
            return nil
        }
        engine = e; sampler = s
        return s
    }

    static func load(_ sound: KeySound, into sampler: AVAudioUnitSampler) throws {
        switch sound.source {
        case .gm(let program, let bankLSB, _):
            try sampler.loadSoundBankInstrument(at: NoteSynth.bankURL, program: program,
                                                bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB),
                                                bankLSB: bankLSB)
        }
    }

    private func syncSound(_ s: AVAudioUnitSampler) {
        guard held.isEmpty, loaded != KeySoundSettings.shared.sound else { return }
        stopNotes()
        loadChosenSound(into: s)
    }

    private func loadChosenSound(into s: AVAudioUnitSampler) {
        let sound = KeySoundSettings.shared.sound
        loaded = sound
        do {
            try NoteSynth.load(sound, into: s)
        } catch {
            if failedSounds.insert(sound).inserted {
                AppLog.log("note synth: \(sound.title) (\(sound.detail)) would not load (\(error.localizedDescription)), plain tone")
            }
        }
    }

    func stop() {
        idle?.cancel(); idle = nil
        stopNotes()
        for n in held { sampler?.stopNote(UInt8(n), onChannel: 0) }
        held = []
        engine?.stop()
        engine = nil; sampler = nil; loaded = nil
    }
}
