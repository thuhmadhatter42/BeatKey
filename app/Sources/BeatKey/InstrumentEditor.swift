import AppKit
import AVFoundation
import CoreAudioKit

final class InstrumentEditor: NSObject, NSWindowDelegate {
    static let shared = InstrumentEditor()
    static let fallbackSize = NSSize(width: 640, height: 420)

    private var window: NSWindow?
    private var editing: AUInstrument?
    private var synth: NoteSynth?

    static func title(_ i: AUInstrument) -> String { "\(i.name) · \(i.maker)" }

    static func size(preferred: NSSize, view: NSSize) -> NSSize {
        if preferred.width > 0, preferred.height > 0 { return preferred }
        if view.width > 0, view.height > 0 { return view }
        return fallbackSize
    }

    func open(_ synth: NoteSynth = .shared) {
        guard let i = synth.settings.sound.instrument else { return }
        if let w = window, editing == i {
            w.makeKeyAndOrderFront(nil)
            return
        }
        close()
        AppLog.log("key player: opening the editor of \(i.fullName)")
        synth.editorVoice { [weak self] v in
            v.auAudioUnit.requestViewController { vc in
                DispatchQueue.main.async {
                    guard synth.settings.sound.instrument == i, let vc else {
                        synth.editorClosed()
                        if synth.settings.sound.instrument == i { synth.settings.report(.noEditor(i)) }
                        return
                    }
                    self?.show(vc, for: i, synth: synth)
                }
            }
        }
    }

    func close() { window?.close() }

    private func show(_ vc: NSViewController, for i: AUInstrument, synth: NoteSynth) {
        let size = InstrumentEditor.size(preferred: vc.preferredContentSize, view: vc.view.frame.size)
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable],
                         backing: .buffered, defer: false)
        w.title = InstrumentEditor.title(i)
        w.appearance = NSAppearance(named: .darkAqua)
        w.isReleasedWhenClosed = false
        w.contentViewController = vc
        w.setContentSize(size)
        w.delegate = self
        w.center()
        w.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        window = w
        editing = i
        self.synth = synth
    }

    func windowWillClose(_ notification: Notification) {
        if let i = editing { AppLog.log("key player: closed the editor of \(i.fullName)") }
        synth?.editorClosed()
        window = nil
        editing = nil
        synth = nil
    }
}
