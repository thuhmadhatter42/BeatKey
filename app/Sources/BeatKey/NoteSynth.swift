import AVFoundation
import AudioToolbox

enum NoteSynthError: LocalizedError {
    case notAnInstrument(String)

    var errorDescription: String? {
        switch self {
        case .notAnInstrument(let name): return "\(name) did not open as an instrument"
        }
    }
}

final class NoteSynth {
    static let shared = NoteSynth()

    static let bankURL = URL(fileURLWithPath:
        "/System/Library/Components/CoreAudio.component/Contents/Resources/gs_instruments.dls")
    static let noteSeconds = 0.45
    static let volume: Float = 0.7
    static let idleSeconds = 5.0

    let settings: KeySoundSettings
    private var engine: AVAudioEngine?
    private(set) var voice: AVAudioUnitMIDIInstrument?
    private(set) var voiced: KeySound?
    private var loading: KeySound?
    private var waiting: [(AVAudioUnitMIDIInstrument) -> Void] = []
    private var sounding: [UInt8] = []
    private var release: DispatchWorkItem?
    private var idle: DispatchWorkItem?
    private var failedOnce = false
    private var editing = false

    init(settings: KeySoundSettings = .shared) {
        self.settings = settings
    }

    func play(midi: Int) { play([midi], seconds: NoteSynth.noteSeconds) }

    func play(_ notes: [Int], seconds: Double, velocity: UInt8 = 90) {
        let chord = notes.map { UInt8(clamping: max(0, min(127, $0))) }
        withVoice(sounding: true, keepCurrent: !held.isEmpty) { [weak self] v in
            guard let self else { return }
            self.stopNotes()
            self.sounding = chord
            for n in chord { v.startNote(n, withVelocity: min(velocity, 127), onChannel: 0) }
            let rel = DispatchWorkItem { [weak self] in self?.stopNotes() }
            self.release = rel
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: rel)
            self.scheduleIdleStop(after: seconds)
        }
    }

    private(set) var held: Set<Int> = []

    func noteOn(_ n: Int, velocity: UInt8) {
        let note = max(0, min(127, n))
        idle?.cancel(); idle = nil
        let others = !held.isEmpty
        held.insert(note)
        withVoice(sounding: true, keepCurrent: others) { [weak self] v in
            guard self?.held.contains(note) == true else { return }
            v.startNote(UInt8(note), withVelocity: min(velocity, 127), onChannel: 0)
        }
    }

    func noteOff(_ n: Int) {
        let note = max(0, min(127, n))
        guard held.remove(note) != nil else { return }
        voice?.stopNote(UInt8(note), onChannel: 0)
        if held.isEmpty { scheduleIdleStop(after: 0) }
    }

    func prepare() { withVoice(sounding: false) { _ in } }

    func editorVoice(_ done: @escaping (AVAudioUnitMIDIInstrument) -> Void) {
        editing = true
        idle?.cancel(); idle = nil
        withVoice(sounding: true, done)
    }

    func editorClosed() {
        editing = false
        keepSound()
        if held.isEmpty { scheduleIdleStop(after: 0) }
    }

    func keepSound() {
        guard let i = voiced?.instrument, let state = voice?.auAudioUnit.fullStateForDocument else { return }
        settings.keep(state, for: i)
    }

    private func withVoice(sounding: Bool, keepCurrent: Bool = false, _ action: @escaping (AVAudioUnitMIDIInstrument) -> Void) {
        guard settings.problem?.silent != true else { return }
        let sound = settings.sound
        let run: (AVAudioUnitMIDIInstrument) -> Void = sounding
            ? { [weak self] v in if self?.running(v) == true { action(v) } }
            : action
        if let v = voice, voiced == sound || keepCurrent {
            run(v)
            return
        }
        waiting.append(run)
        load(sound)
    }

    private func load(_ sound: KeySound) {
        guard loading != sound else { return }
        loading = sound
        NoteSynth.makeVoice(sound, settings: settings) { [weak self] result in
            guard let self, self.loading == sound else { return }
            self.loading = nil
            let ready = self.waiting
            self.waiting = []
            switch result {
            case .success(let v):
                self.use(v, for: sound)
                ready.forEach { $0(v) }
            case .failure(let error):
                guard self.settings.sound == sound, let i = sound.instrument else { return }
                self.settings.report(.wontLoad(i, reason: error.localizedDescription))
            }
        }
    }

    static func makeVoice(_ sound: KeySound, settings: KeySoundSettings,
                          done: @escaping (Swift.Result<AVAudioUnitMIDIInstrument, Error>) -> Void) {
        switch sound.source {
        case .gm(let program, let bankLSB, _):
            let s = AVAudioUnitSampler()
            do {
                try s.loadSoundBankInstrument(at: NoteSynth.bankURL, program: program,
                                              bankMSB: UInt8(kAUSampler_DefaultMelodicBankMSB), bankLSB: bankLSB)
            } catch {
                AppLog.log("note synth: \(sound.title) (\(sound.detail)) would not load (\(error.localizedDescription)), plain tone")
            }
            done(.success(s))
        case .audioUnit(let i):
            AVAudioUnit.instantiate(with: i.componentDescription, options: .loadOutOfProcess) { unit, error in
                DispatchQueue.main.async {
                    guard let m = unit as? AVAudioUnitMIDIInstrument else {
                        done(.failure(error ?? NoteSynthError.notAnInstrument(i.fullName)))
                        return
                    }
                    if let state = settings.state(for: i) { m.auAudioUnit.fullStateForDocument = state }
                    AppLog.log("key player: \(i.fullName) opened \(m.auAudioUnit.isLoadedInProcess ? "inside Beat Key" : "in its own process")")
                    done(.success(m))
                }
            }
        }
    }

    private func use(_ v: AVAudioUnitMIDIInstrument, for sound: KeySound) {
        keepSound()
        stopNotes()
        if let old = voice {
            for n in held { old.stopNote(UInt8(n), onChannel: 0) }
            old.engine?.stop()
            old.engine?.detach(old)
        }
        engine = nil
        voice = v
        voiced = sound
    }

    private func running(_ v: AVAudioUnitMIDIInstrument) -> Bool {
        if let e = engine, e.isRunning, v.engine === e { return true }
        engine?.stop()
        v.engine?.detach(v)
        let e = AVAudioEngine()
        e.attach(v)
        e.connect(v, to: e.mainMixerNode, format: nil)
        e.mainMixerNode.outputVolume = NoteSynth.volume
        do {
            try e.start()
        } catch {
            if !failedOnce { AppLog.log("note synth: audio engine would not start: \(error.localizedDescription)") }
            failedOnce = true
            e.detach(v)
            engine = nil
            return false
        }
        engine = e
        return true
    }

    private func scheduleIdleStop(after seconds: Double) {
        idle?.cancel()
        let stop = DispatchWorkItem { [weak self] in
            guard let self, self.held.isEmpty, !self.editing else { return }
            self.stop()
        }
        idle = stop
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + NoteSynth.idleSeconds, execute: stop)
    }

    private func stopNotes() {
        release?.cancel(); release = nil
        for n in sounding { voice?.stopNote(n, onChannel: 0) }
        sounding = []
    }

    func stop() {
        idle?.cancel(); idle = nil
        stopNotes()
        for n in held { voice?.stopNote(UInt8(n), onChannel: 0) }
        held = []
        engine?.stop()
        if let v = voice { v.engine?.detach(v) }
        engine = nil
    }
}
