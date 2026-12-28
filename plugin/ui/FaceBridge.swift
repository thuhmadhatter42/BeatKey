import AppKit
import Combine
import SwiftUI

// The face's entry and its reading of the instance. The shims call bkp_view_create(token) (C); this
// file answers it with the SwiftUI face in an NSHostingView. Everything the face knows about the
// instance comes through bkp_view_read(token) and goes back through the bkp_view_* actions: by token,
// never by pointer (bkp_view.h).

/// The C entry the shims call (bkp_view.h). Main thread. An autoreleased NSView, or nil (logged).
@_cdecl("bkp_view_create")
public func bkp_view_create(_ token: UInt64) -> UnsafeMutableRawPointer? {
    FaceLog.install()
    guard token != 0 else {
        FaceLog.line(0, "view: no token (the instance never registered a face); no face")
        PluginErrorLog.write(.faceLoad, "no face: the instance never registered one (no token)")
        return nil
    }
    guard Thread.isMainThread else {
        FaceLog.line(token, "REFUSED: the host asked for the face off the main thread; no face")
        PluginErrorLog.write(.faceLoad, "no face: the host asked for it off the main thread")
        return nil
    }
    Textures.ownBundle = FaceHouse.bundle   // the faceplate's grain, from the plug-in's own Resources
    let view = FaceHostView(token: token)
    return Unmanaged.passRetained(view).autorelease().toOpaque()
}

/// bkp.h's failure hook (installed by bkp_view.c at load): a C-side failure as ONE beatkey.log line, so the
/// app's REPORT carries it. plugin.log already has the line (bkp_fail wrote it). Any non-audio thread.
@_cdecl("bkp_face_failure")
public func bkp_face_failure(_ source: UnsafePointer<CChar>?, _ line: UnsafePointer<CChar>?) {
    let src = source.map { String(cString: $0) } ?? ""
    let text = line.map { String(cString: $0) } ?? "(no line)"
    guard let s = PluginErrorLog.Source(rawValue: src) else {
        // a BKP_FAIL_* with no Source case: face_test refuses that build; say it loud if one slips through
        FaceLog.line(0, "REFUSED: failure source '\(src)' is not a PluginErrorLog source; not in beatkey.log: \(text)")
        return
    }
    if !PluginErrorLog.write(s, text) { FaceLog.line(0, "beatkey.log not writable; this failure is in plugin.log only: \(text)") }
}

@_cdecl("bkp_face_changed")
public func bkp_face_changed() {
    FaceModel.changed()
}

/// The face's size now (ADVANCED widens it), for the shims' getSize (bkp_view.h). Main thread.
@_cdecl("bkp_face_size")
public func bkp_face_size(_ w: UnsafeMutablePointer<Int32>?, _ h: UnsafeMutablePointer<Int32>?) {
    let s = FaceHostView.size
    w?.pointee = Int32(s.width.rounded())
    h?.pointee = Int32(s.height.rounded())
}

final class FaceHostView: NSView {
    let model: FaceModel
    let face: NSHostingView<FaceRoot>
    private let grip = FaceGrip()
    private var sizeWatch: AnyCancellable?
    private var windowWatch: [NSObjectProtocol] = []

    init(token: UInt64) {
        model = FaceModel(token: token)
        face = NSHostingView(rootView: FaceRoot(model: model))
        super.init(frame: NSRect(origin: .zero, size: FaceHostView.size))
        appearance = NSAppearance(named: .darkAqua)
        postsFrameChangedNotifications = true
        grip.onEnd = { FaceLog.line(token, "face: resized to \(Int((FaceSettings.shared.scale * 100).rounded()))%; size \(FaceHostView.sizeText)") }
        addSubview(face)
        addSubview(grip)
        fit()
        let settings = FaceSettings.shared
        sizeWatch = settings.$advanced.removeDuplicates().map { _ in true }
            .merge(with: settings.$scale.removeDuplicates().map { _ in false })
            .dropFirst(2).receive(on: DispatchQueue.main).sink { [weak self] advancedChanged in
                self?.follow()
                if advancedChanged {
                    FaceLog.line(token, "face: advanced \(settings.advanced ? "on" : "off"); size \(FaceHostView.sizeText)")
                }
            }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not from a nib") }

    deinit {
        windowWatch.forEach(NotificationCenter.default.removeObserver)
    }

    static var fullSize: CGSize { FaceplateFace.pluginSize(advanced: FaceSettings.shared.advanced) }
    static var size: CGSize {
        let s = fullSize, k = FaceSettings.shared.scale
        return CGSize(width: (s.width * k).rounded(), height: (s.height * k).rounded())
    }
    static var sizeText: String { "\(Int(size.width)) x \(Int(size.height))" }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { FaceHostView.size }

    private func follow() {
        setFrameSize(FaceHostView.size)
        fit()
        invalidateIntrinsicContentSize()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        fit()
    }

    private func fit() {
        face.frame = bounds
        grip.frame = NSRect(x: bounds.width - FaceGrip.side, y: bounds.height - FaceGrip.side, width: FaceGrip.side, height: FaceGrip.side)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        windowWatch.forEach(NotificationCenter.default.removeObserver)
        windowWatch = []
        if let w = window {
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification] {
                windowWatch.append(NotificationCenter.default.addObserver(forName: name, object: w, queue: .main) { [weak self] _ in self?.followScreen() })
            }
        }
        followScreen()
    }

    override func viewDidHide() {
        super.viewDidHide()
        followScreen()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        followScreen()
    }

    var onScreen: Bool {
        guard let w = window else { return false }
        return w.occlusionState.contains(.visible) && !w.isMiniaturized && !isHiddenOrHasHiddenAncestor
    }

    private func followScreen() {
        if onScreen { model.start() } else { model.stop() }
    }
}

final class FaceGrip: NSView {
    static let side: CGFloat = 16
    var onEnd: (() -> Void)?
    private var start: (mouse: NSPoint, scale: CGFloat)?

    override var isFlipped: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let w = bounds.width, unit = w / FaceGrip.side
        let lines = NSBezierPath()
        for k in [4, 8, 12] as [CGFloat] {
            lines.move(to: NSPoint(x: w - 2 * unit, y: w - k * unit))
            lines.line(to: NSPoint(x: w - k * unit, y: w - 2 * unit))
        }
        lines.lineWidth = unit
        NSColor(white: 1, alpha: 0.45).setStroke()
        lines.stroke()
    }

    override func resetCursorRects() {
        if #available(macOS 15.0, *) { addCursorRect(bounds, cursor: .frameResize(position: .bottomRight, directions: .all)) }
    }

    override func mouseDown(with event: NSEvent) {
        start = (NSEvent.mouseLocation, FaceSettings.shared.scale)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let at = NSEvent.mouseLocation
        FaceSettings.shared.scale = FaceGrip.scale(from: start.scale, dx: at.x - start.mouse.x, dy: start.mouse.y - at.y, full: FaceHostView.fullSize)
    }

    override func mouseUp(with event: NSEvent) {
        if let start, start.scale != FaceSettings.shared.scale { onEnd?() }
        start = nil
    }

    static func scale(from k: CGFloat, dx: CGFloat, dy: CGFloat, full: CGSize) -> CGFloat {
        let moved = (dx * full.width + dy * full.height) / (full.width * full.width + full.height * full.height)
        return FaceSettings.clampScale(k + moved)
    }
}

/// The plug-in's log, from Swift: plugin.log through the core's one writer (bk_log), under the
/// instance's area when there is one. Also the sink of the shared code (SharedLog), set once.
///
/// One failure = one line in each file. PluginErrorLog.write puts a failure in beatkey.log and also
/// hands it to SharedLog; every plug-in call site of PluginErrorLog already writes that failure's
/// plugin.log line itself, under the instance's area (the SEND / download / face lines), so the sink
/// does not copy PluginErrorLog's lines into plugin.log a second time.
enum FaceLog {
    private static var installed = false
    /// PluginErrorLog's SharedLog tag (it passes its own name).
    static let errorLogTag = "PluginErrorLog"

    static func install() {
        guard !installed else { return }
        installed = true
        SharedLog.sink = { tag, line in
            guard tag != FaceLog.errorLogTag else { return }
            FaceLog.line(0, "[\(tag)] \(line)")
        }
    }

    static func line(_ token: UInt64, _ text: String) {
        text.withCString { bkp_view_log(token, $0) }
    }

    static func send(_ token: UInt64, what: String, value: String, ok: Bool, outcome: String) {
        what.withCString { w in value.withCString { v in outcome.withCString { o in
            bkp_view_log_send(token, w, v, ok ? 1 : 0, o)
        } } }
    }

    /// plugin.log (+ plugin.log.1 when it rolled) and beatkey.log (the plug-in's failures, PluginErrorLog,
    /// beside the app's own lines): what Report attaches.
    static var files: [URL] {
        var buf = [CChar](repeating: 0, count: 1024)
        let path = String(cString: bk_log_path(&buf, buf.count))
        var out: [URL] = []
        if !path.isEmpty { out += [URL(fileURLWithPath: path), URL(fileURLWithPath: path + ".1")] }
        out.append(PluginErrorLog.file)
        return out.filter { FileManager.default.fileExists(atPath: $0.path) }
    }
}

/// A fixed-size C char array (a tuple in Swift) as a String.
func cString<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in
        let bytes = raw.bindMemory(to: CChar.self)
        guard let base = bytes.baseAddress else { return "" }
        return String(cString: base)   // the C side always NUL-terminates
    }
}

struct FaceState: Equatable {
    var alive = false
    var key: String?
    var pin: String?
    var file: String?
    var bpm: Double?
    var bpmExact = false
    var mult = 0
    var hostTempo: Double?
    var bypass = false
    var format = ""
    var status = ""
    var top: [Choice] = []
    var ranking: KeyRanking?
    var ruledOut: UInt32 = 0
    var tuningCents: Double?
    var chroma: [Double]?
    var song: UInt64 = 0
    var readings: UInt64 = 0
    var hasReading = false
    var sameKey = 0
    var stale = false
    var silent = false
    var error = false
    var clips = false
    var noBPMLine: String { clips && hasReading ? "This clip is too short for a BPM." : "No BPM yet." }
    var analyzing = false
    var midi = false
    var midiRoute = 0
    var midiSounding: String?

    struct Choice: Equatable { var name: String; var percent: Int }

    static func read(_ token: UInt64) -> FaceState {
        var s = bkp_view_state()
        guard bkp_view_read(token, &s) == 0, s.alive != 0 else { return FaceState() }
        var f = FaceState()
        f.alive = true
        f.key = s.has_key != 0 ? cString(s.key) : nil
        let pin = cString(s.pin)
        f.pin = pin.isEmpty ? nil : pin
        let file = cString(s.file)
        f.file = file.isEmpty ? nil : file
        f.bpm = s.has_bpm != 0 && s.bpm.isFinite && s.bpm > 0 ? s.bpm : nil
        f.bpmExact = s.bpm_exact != 0
        f.mult = Int(s.tempo_mult)
        f.hostTempo = s.host_tempo > 0 && s.host_tempo.isFinite ? s.host_tempo : nil
        f.bypass = s.bypass != 0
        f.format = cString(s.format)
        f.status = cString(s.status)
        f.clips = s.clip_state != 0
        f.analyzing = s.clip_state == 2
        f.hasReading = s.snap.has_reading != 0
        f.readings = s.snap.readings
        f.song = s.snap.song
        f.stale = s.snap.has_reading != 0 && s.snap.reading_song < s.snap.song
        f.silent = s.snap.silent != 0
        f.error = s.snap.error != 0
        f.midi = s.midi != 0
        f.midiRoute = Int(s.midi_route)
        f.midiSounding = s.midi_sounding >= 0 ? bk_key_name(s.midi_sounding).map { String(cString: $0) } : nil
        if f.hasReading {
            let r = s.snap.reading
            f.sameKey = Int(r.same_key)
            f.top = [r.keys.0, r.keys.1, r.keys.2].compactMap { k in
                let n = cString(k.name)
                return n.isEmpty ? nil : Choice(name: n, percent: Int(k.percent.rounded()))
            }
            if r.has_ranking != 0 {
                f.ranking = KeyRanking(ranks: withUnsafeBytes(of: r.rank) { Array($0.bindMemory(to: Int8.self)) },
                                       shares: withUnsafeBytes(of: r.share) { Array($0.bindMemory(to: Double.self)) })
                f.ruledOut = r.ruled_out
            }
            f.tuningCents = r.has_tuning != 0 && r.tuning_cents.isFinite ? r.tuning_cents : nil
            let c = [r.chroma.0, r.chroma.1, r.chroma.2, r.chroma.3, r.chroma.4, r.chroma.5,
                     r.chroma.6, r.chroma.7, r.chroma.8, r.chroma.9, r.chroma.10, r.chroma.11]
            f.chroma = c.allSatisfy { $0.isFinite } && c.contains { $0 > 0 } ? c : nil
        }
        return f
    }

    var factor: TempoFactor { mult < 0 ? .half : mult > 0 ? .double : .one }

    var bpmText: String? {
        guard let bpm else { return nil }
        return Tempo.text(bpm: bpmExact ? nil : String(format: "%.1f", bpm), exact: bpmExact ? bpm : nil)
    }
}

extension TempoFactor {
    /// The instance's -1 / 0 / +1.
    var mult: Int32 {
        switch self {
        case .one: return 0
        case .double: return 1
        case .half: return -1
        }
    }
}
