import Foundation

final class PluginChordListener {
    static let shared = PluginChordListener()

    private let transport: PluginSendListener.Transport
    private let copied: (ClipChord, Int) -> Void
    private let dropped: (ClipChord, CGPoint) -> Void
    private var installed = false

    init(transport: PluginSendListener.Transport = .distributed,
         copied: @escaping (ClipChord, Int) -> Void = { ChordIn.shared.copied($0, change: $1) },
         dropped: @escaping (ClipChord, CGPoint) -> Void = { ChordIn.shared.dropped($0, at: $1) }) {
        self.transport = transport
        self.copied = copied
        self.dropped = dropped
    }

    func install() {
        guard !installed else { return }
        installed = true
        transport.observe(PluginChord.name) { [weak self] info in self?.handle(info) }
    }

    private func handle(_ info: [AnyHashable: Any]?) {
        let d = PluginChord.Message.decode(info)
        guard let m = d.message else {
            AppLog.log("ERROR plug-in chord refused: \(d.refusal ?? "unreadable")")
            return
        }
        AppLog.log("plug-in chord \(m.move.rawValue): \(m.notes.count) notes, \(m.bars) bar")
        let chord = ClipChord(notes: m.notes, bars: m.bars)
        switch m.move {
        case .copied: copied(chord, m.clipboard)
        case .dropped: if let at = m.at { dropped(chord, at) }
        }
    }
}
