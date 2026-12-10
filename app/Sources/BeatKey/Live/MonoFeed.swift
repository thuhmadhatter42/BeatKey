import CoreAudio
import Foundation

final class MonoFeed {
    private let label: String
    private var resampler: Resampler?
    private var rate = 0.0
    private var said = Set<String>()

    init(label: String) { self.label = label }

    func process(_ list: UnsafeMutableAudioBufferListPointer, rate now: Double) -> [Float] {
        if now != rate { resampler = Resampler(from: now); rate = now }
        guard let r = resampler else { note("no resampler for \(now) Hz"); return [] }
        return r.process(PCM.mono(list))
    }

    func note(_ why: String) {
        guard said.insert(why).inserted else { return }
        AppLog.log("ERROR system audio buffers: \(label): \(why); these buffers are dropped (Listen hears nothing from them)")
    }
}
