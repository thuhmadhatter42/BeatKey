import Foundation

final class PluginChordListener {
    static let shared = PluginChordListener()

    private let transport: PluginSendListener.Transport
    private let copied: (ClipChord, Int) -> Void
    private let dragged: (ClipChord, CGRect?) -> Void
    private var installed = false

    init(transport: PluginSendListener.Transport = .distributed,
         copied: @escaping (ClipChord, Int) -> Void = { ChordIn.shared.copied($0, change: $1) },
         dragged: @escaping (ClipChord, CGRect?) -> Void = { ChordIn.shared.dragStarted($0, from: $1) }) {
        self.transport = transport
        self.copied = copied
        self.dragged = dragged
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
        case .dragged: dragged(chord, m.frame)
        }
    }
}
