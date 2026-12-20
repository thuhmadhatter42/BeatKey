import AppKit
import Combine
import SwiftUI

/// What the menu-bar item says: "Ebm 128.0" and the confidence lamp, for the reading on the LCD.
/// nil text = no reading (the key glyph and a dash).
struct MenuBarReadout: Equatable {
    var text: String?
    var lamp: Lamp?
    /// The last reading shown while nothing is on the readout: drawn dimmed.
    var dim = false
    /// Manual Key Selection on show (ManualKeySelection.swift): the key is the one the user forced,
    /// so no confidence lamp (no UNSURE at 0 %, no LOCKED): the key glyph is drawn white, like the
    /// dial's white MANUAL. `lamp` is nil then.
    var manual = false
    /// The full line for the menu's first row and VoiceOver.
    var detail: String

    static let idle = MenuBarReadout(text: nil, lamp: nil, detail: "No reading yet")

    /// The reading `r` as the menu bar shows it: top key, then the BPM to one decimal at `factor`.
    /// `choice` = the Manual Key Selection; when it belongs to `r0` its key shows, in the manual look.
    static func of(_ r0: Result, factor: TempoFactor = .one, lamp: Lamp? = nil, status: String? = nil,
                   held: Bool = false,
                   choice: KeyChoice? = SpellingSettings.shared.manualKey,
                   ruling: KeyRuling? = SpellingSettings.shared.ruling) -> MenuBarReadout {
        let manual = choice?.matches(r0) ?? false
        let r = r0.respelled(choice: choice, ruling: ruling)
        let bpm = Tempo.text(r, factor: factor).flatMap(Double.init).map { String(format: "%.1f", $0) }
        let key = r.keyInUse?.name
        let parts = [key, bpm].compactMap { $0 }
        guard !parts.isEmpty else { return MenuBarReadout(text: nil, lamp: nil, detail: "Nothing read") }
        let lampNow = manual ? nil : lamp ?? Lamp.of(r)
        var detail = [key.map { "Key \($0)" }, Tempo.text(r, factor: factor).map { "\($0) BPM" }].compactMap { $0 }
        if manual { detail.append(ManualLook.word.capitalized) }
        else if let s = status ?? Faceplate.confidenceLine(r) { detail.append(s.capitalized) }
        let line = parts.joined(separator: " ")
        return MenuBarReadout(text: held ? "⏸ " + line : line, lamp: lampNow, manual: manual,
                              detail: (held ? "Held · " : "") + detail.joined(separator: " · "))
    }

    /// The engine's reading: the finished download, or the file paged to on the LCD.
    static func of(_ state: ViewState, page: Int, factor: TempoFactor,
                   choice: KeyChoice? = SpellingSettings.shared.manualKey,
                   ruling: KeyRuling? = SpellingSettings.shared.ruling) -> MenuBarReadout {
        if let f = state.fileReading(page: page) { return of(f.result, factor: factor, choice: choice, ruling: ruling) }
        switch state {
        case .working(let s):
            return MenuBarReadout(text: nil, lamp: .listening, detail: Faceplate.stageText(s).capitalized)
        default:
            return Result.keyOnly(choice).map { of($0, factor: factor, choice: choice, ruling: ruling) } ?? .idle
        }
    }

    /// Listen's reading; nil when Listen is off (the engine's reading shows).
    static func of(live: LiveState, source: String, factor: TempoFactor, held: Bool = false,
                   choice: KeyChoice? = SpellingSettings.shared.manualKey,
                   ruling: KeyRuling? = SpellingSettings.shared.ruling) -> MenuBarReadout? {
        switch live {
        case .off:
            return nil
        case .failed:
            return MenuBarReadout(text: nil, lamp: nil, detail: "Listening stopped")
        case .listening:
            if let r = Result.keyOnly(choice) { return of(r, factor: factor, choice: choice, ruling: ruling) }
            return MenuBarReadout(text: nil, lamp: .listening, detail: "Listening · \(source)")
        case .reading(let r), .held(let r), .stopped(let r):
            let m = of(r, factor: factor, lamp: live.lamp, status: live.status(source: source), held: held,
                       choice: choice, ruling: ruling)
            // No key in the menu bar until Beat Key is sure (green): an unsure guess is not a key.
            // The coloured key says how far along it is; the popover still shows the top 3.
            // A Manual Key Selection is not a guess: its key shows at once.
            guard m.text != nil, live.lamp == .locked || held || m.manual else {
                return MenuBarReadout(text: nil, lamp: live.lamp ?? .listening, detail: m.detail)
            }
            return m
        }
    }

    /// Spoken by VoiceOver for the status item.
    var accessibilityLabel: String {
        "\(Brand.name): \(detail)" + (manual ? ", selected manually" : lamp.map { ", \($0.spoken)" } ?? "")
    }
}

/// The menu-bar item (NSStatusItem: one mechanism on macOS 12 and later; MenuBarExtra is 13+ and
/// would need a second, fallback path for 12). The title follows the LCD's reading. A click opens
/// the pocket faceplate (an NSPopover holding PocketView); a right-click or Control-click opens
/// the short menu (listen, new song, hold, analyze, window, settings, quit). QUIT lives only here
/// and in the app menu: the pocket has no QUIT of its own (option C, J 2026-11-22).
final class StatusItemController: NSObject, NSMenuDelegate, NSPopoverDelegate {
    static let shared = StatusItemController()

    private var item: NSStatusItem?
    private var bag = Set<AnyCancellable>()
    private(set) var readout = MenuBarReadout.idle
    private var palette = Palette(accent: AccentSettings.shared.effective, highContrast: false)
    private let menu = NSMenu()
    private let detailRow = NSMenuItem(title: "", action: nil, keyEquivalent: "")
    private let popover = NSPopover()
    /// The clipboard link and source name, shared with the window (BeatKeyApp owns it).
    private var extras = PocketExtras()

    private weak var engine: Engine?
    private weak var live: LiveController?
    private var toggleListening: (() -> Void)?
    private var newSong: (() -> Void)?
    private var toggleHold: (() -> Void)?

    /// Called once the window is up (BeatKeyApp.launch).
    func install(engine: Engine, model: FaceplateModel, live: LiveController, tuning: TuningSettings,
                 recents: RecentStore, display: DisplaySettings, shortcuts: ShortcutStore, extras: PocketExtras,
                 toggleListening: @escaping () -> Void, newSong: @escaping () -> Void,
                 toggleHold: @escaping () -> Void = {}, showAgain: @escaping (Reading) -> Void) {
        guard item == nil else { return }
        self.extras = extras
        let it = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item = it
        menu.delegate = self
        menu.autoenablesItems = false
        if let b = it.button {
            b.target = self
            b.action = #selector(clicked(_:))
            b.sendAction(on: [.leftMouseUp, .rightMouseUp])
            b.addSubview(StatusDropView(frame: b.bounds))   // files dragged onto the icon
        }
        self.engine = engine
        self.live = live
        self.toggleListening = toggleListening
        self.newSong = newSong
        self.toggleHold = toggleHold
        // the key is drawn in the display colour (and High Contrast's manual white): both come in
        // here from their one owner, so a new colour redraws the key like a new reading does
        let palette = AccentSettings.shared.$effective.removeDuplicates()
            .combineLatest(display.$highContrast.removeDuplicates())
            .map { Palette(accent: $0, highContrast: $1) }
        Publishers.CombineLatest(
            Publishers.CombineLatest4(engine.$state, model.$pager, model.$tempoFactor,
                                      live.$state.combineLatest(live.$sourceName)),
            recents.$readings.combineLatest(live.$isHeld, SpellingSettings.shared.keyState, palette))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] a, b in
                let (state, pager, factor, l) = a
                let (readings, held, key, palette) = b
                let r = MenuBarReadout.of(live: l.0, source: l.1, factor: factor, held: held, choice: key.choice, ruling: key.ruling)
                    ?? MenuBarReadout.of(state, page: pager.index, factor: factor, choice: key.choice, ruling: key.ruling)
                _ = readings; self?.show(r, palette: palette)
            }
            .store(in: &bag)
        UpdateReminder.shared.$pending.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self = self else { return }
                self.show(self.readout, palette: self.palette)
            }
            .store(in: &bag)

        var actions = PocketActions.wired(surface: "pocket", engine: engine, model: model, live: live, tuning: tuning,
                                          recents: recents, extras: extras, toggleListening: toggleListening,
                                          newSong: newSong, toggleHold: toggleHold, showAgain: showAgain,
                                          close: { [weak self] in self?.closePopover() })
        actions.wireHarmony(surface: "pocket", engine: engine, model: model, live: live, display: display)
        actions.toggleAdvanced = { display.advanced.toggle() }
        let root = PocketContainer(engine: engine, model: model, live: live, tuning: tuning, recents: recents,
                                   display: display, shortcuts: shortcuts, extras: extras, actions: actions) { [weak self] size in
            guard let self = self, size.width > 0, size.height > 0 else { return }
            if self.popover.contentSize != size { self.popover.contentSize = size }
        }
        let host = NSHostingController(rootView: root)
        popover.contentViewController = host
        popover.behavior = .transient
        popover.delegate = self
        popover.animates = false
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.contentSize = host.view.fittingSize
    }

    /// Draws `r`, its key in `palette` (the display colour in use, from AccentSettings).
    func show(_ r: MenuBarReadout, palette: Palette) {
        self.palette = palette
        if r.manual != readout.manual { AppLog.log(StatusItemController.manualSwitchLine(r)) }
        readout = r
        guard let button = item?.button else { return }
        // The key (gold = no reading, white = Manual Key Selection, else the lamp's colour) sits
        // AFTER the reading, and the item is as wide as its content (frozen while the popover is open).
        button.image = MenuBarImage.make(r.lamp, manual: r.manual, palette: palette)
        button.imagePosition = .imageTrailing
        button.alignment = .center
        let quiet = r.dim || r.text == nil
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        let title = NSMutableAttributedString()
        if UpdateReminder.shared.pending != nil {
            title.append(NSAttributedString(string: "● ", attributes: [.font: font, .foregroundColor: NSColor.systemOrange]))
        }
        title.append(NSAttributedString(string: r.text.map { $0 + " " } ?? "", attributes: [
            .font: font,
            .foregroundColor: quiet ? NSColor.secondaryLabelColor : NSColor.labelColor,
        ]))
        button.attributedTitle = title
        let note = UpdateReminder.shared.pending.map { "Update ready: \(Brand.name) \($0). " } ?? ""
        button.setAccessibilityLabel(note + r.accessibilityLabel)
        button.toolTip = note + r.detail
        if let f = button.window?.frame, f != lastItemFrame {
            AppLog.log("menu-bar item frame \(NSStringFromRect(f)) showing \(r.text ?? "-")")
            lastItemFrame = f
        }
    }

    private var lastItemFrame: NSRect = .zero

    /// The beatkey.log line when the item switches into or out of Manual Key Selection.
    static func manualSwitchLine(_ r: MenuBarReadout) -> String {
        r.manual ? "menu-bar item: manual key \(r.text ?? "-") (white key, no lamp)"
            : "menu-bar item: manual off; showing \(r.text ?? "-") with the \(r.lamp?.spoken ?? "no") lamp"
    }

    func popoverDidClose(_ notification: Notification) {
        item?.length = NSStatusItem.variableLength
    }

    // MARK: click = popover, right-click = menu

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let e = NSApp.currentEvent
        if e?.type == .rightMouseUp || e?.modifierFlags.contains(.control) == true { showMenu() }
        else if UpdateReminder.shared.pending != nil { UpdateReminder.shared.open() }
        else { togglePopover() }
    }

    private func showMenu() {
        AppLog.log("pocket: menu-bar menu (right-click)")
        popover.performClose(nil)
        guard let it = item else { return }
        it.menu = menu
        it.button?.performClick(nil)
        it.menu = nil
    }

    func togglePopover() {
        guard let button = item?.button else { return }
        if popover.isShown { popover.performClose(nil); return }
        extras.refresh(live: live)
        item?.length = button.frame.width
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func closePopover() { popover.performClose(nil) }

    // MARK: menu (right-click)

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        detailRow.title = readout.detail
        detailRow.isEnabled = false
        menu.addItem(detailRow)
        if let v = UpdateReminder.shared.pending {
            let update = NSMenuItem(title: "\(Brand.name) \(v) is ready…", action: #selector(showUpdate), keyEquivalent: "")
            update.target = self
            menu.addItem(update)
        }
        menu.addItem(.separator())
        let active = live?.state.isActive ?? false
        let source = live?.settings.sourceName(devices: InputDevice.all()) ?? ""
        let listen = NSMenuItem(title: active ? "Stop Listening" : "Start Listening · \(source)",
                                action: #selector(listenToggled), keyEquivalent: "")
        listen.target = self
        listen.isEnabled = active || !(engine?.state.isBusy ?? false)
        menu.addItem(listen)
        let reset = NSMenuItem(title: "New Song (Reset Listening)", action: #selector(newSongChosen), keyEquivalent: "")
        reset.target = self
        reset.isEnabled = active
        menu.addItem(reset)
        let hold = NSMenuItem(title: "Hold Reading", action: #selector(holdChosen), keyEquivalent: "")
        hold.target = self
        hold.state = (live?.isHeld ?? false) ? .on : .off
        hold.isEnabled = (live?.isHeld ?? false) || (active && live?.state.result != nil)
        menu.addItem(hold)
        let analyze = NSMenuItem(title: "Analyze a File…", action: #selector(analyzeFile), keyEquivalent: "")
        analyze.target = self
        analyze.isEnabled = !(engine?.state.isBusy ?? false)
        menu.addItem(analyze)
        menu.addItem(.separator())
        let show = NSMenuItem(title: "Show \(Brand.name)", action: #selector(showWindow), keyEquivalent: "")
        show.target = self
        menu.addItem(show)
        let settings = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: "")
        settings.target = self
        menu.addItem(settings)
        let quit = NSMenuItem(title: Brand.quit, action: #selector(quit), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
    }

    @objc private func analyzeFile() {
        StatusItemController.bringWindowForward()
        Intake.analyzeAFile()
    }

    @objc private func showUpdate() { UpdateReminder.shared.open() }
    @objc private func showWindow() { StatusItemController.bringWindowForward() }
    @objc private func quit() {
        AppLog.log("pocket: menu-bar menu: quit")
        NSApp.terminate(nil)
    }
    @objc private func openSettings() { SettingsOpener.open() }
    @objc private func listenToggled() { toggleListening?() }
    @objc private func newSongChosen() { newSong?() }
    @objc private func holdChosen() { toggleHold?() }

    /// The faceplate window to the front (it may be minimised or behind other apps). False = there
    /// is no window to bring (the caller logs it).
    @discardableResult
    static func bringWindowForward() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        guard let w = NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) }) else { return false }
        if w.isMiniaturized { w.deminiaturize(nil) }
        w.makeKeyAndOrderFront(nil)
        return true
    }
}

/// The controls of both surfaces (the popover and the window), wired once to the same calls the
/// menus make. `close` hides the surface first where it is a popover (the window passes nothing).
extension PocketActions {
    static func wired(surface: String, engine: Engine, model: FaceplateModel, live: LiveController,
                      tuning: TuningSettings, recents: RecentStore, extras: PocketExtras,
                      toggleListening: @escaping () -> Void, newSong: @escaping () -> Void,
                      toggleHold: @escaping () -> Void, showAgain: @escaping (Reading) -> Void,
                      close: @escaping () -> Void = {}) -> PocketActions {
        func log(_ s: String) { AppLog.log("\(surface): \(s)") }
        var a = PocketActions()
        let shown = { PocketState.shown(engine.state, live: live.state, page: model.pager) }
        a.setFactor = { f in log("tempo factor \(f.label ?? "x1")"); model.tempoFactor = f }
        a.page = { step in
            log(step < 0 ? "previous file" : "next file")
            if step < 0 { model.pager.previous() } else { model.pager.next() }
        }
        let download = {
            guard Faceplate.isLit(model.url, busy: engine.state.isBusy) else {
                log("download refused (beep): " + (engine.state.isBusy ? "a job is running" : "the field holds no http link"))
                NSSound.beep(); return
            }
            guard Faceplate.loginPrompt(engine.state, url: model.url) == nil else {
                log("download refused (beep): YouTube asks for a login first")
                NSSound.beep(); return
            }
            log("download")
            model.lastAction = .download
            engine.download(model.url.trimmingCharacters(in: .whitespacesAndNewlines))
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        a.download = download
        a.pickFormat = {
            let now = DownloadFormatSettings.shared.format
            log("download format menu")
            PopupMenu.show(DownloadFormat.allCases.map { f in
                PopupMenu.Item(title: f.menuTitle, checked: f == now) { DownloadFormatSettings.shared.set(f, from: surface) }
            })
        }
        a.pasteAndDownload = { link in log("paste + download from the clipboard"); model.url = link; download() }
        // the window's LOG IN TO YOUTUBE cap runs the login (one login path); the window overrides this
        a.openLogin = { log("log in: to the window"); close(); StatusItemController.bringWindowForward() }
        a.toggleListen = { log(live.state.isActive ? "stop listening" : "start listening"); toggleListening() }
        a.newSong = { log("new song (reset listening)"); newSong() }
        a.toggleHold = { log(live.isHeld ? "release hold" : "hold reading"); toggleHold() }
        a.manualMenu = {
            guard let r = shown() else { NSSound.beep(); return }
            log("manual key menu")
            let now = r.keyInUse.flatMap { KeyNames.parse($0.name) }
            PopupMenu.show(KeyChoice.allKeys.enumerated().flatMap { i, k -> [PopupMenu.Item] in
                let kc = KeyNames.parse(k)
                let item = PopupMenu.Item(title: k, checked: kc?.pitchClass == now?.pitchClass && kc?.minor == now?.minor) {
                    ManualMenu.pin(k, engine: engine, live: live, model: model)
                }
                return i == 12 ? [.separator, item] : [item]
            })
        }
        a.pickSource = { log("source menu"); SourceMenu.show(live: live, extras: extras, close: close) }
        // the pocket's drop zone, clicked (files dropped on the pocket go to Intake.drop, logged there)
        a.analyzeFile = {
            log("analyze a file")
            close()
            StatusItemController.bringWindowForward()
            Intake.analyzeAFile()
        }
        a.sendDAW = {
            guard let r = shown() else { DAWSendController.refuse("no reading on show", lcd: SendNotice.noReading); return }
            log("send to DAW")
            close()
            DAWSendController.send(r, toAll: false)
        }
        a.sendAutoTune = {
            log("send to auto-tune")
            guard let key = shown()?.keyInUse?.name else { log("send to auto-tune: no key on show (beep)"); NSSound.beep(); return false }
            guard AutoTuneSend.sendAll(key: key, referencePitch: tuning.reference)
            else { log("send to auto-tune \(key): nothing took it (beep)"); NSSound.beep(); return false }
            return true
        }
        a.exportMidi = {
            guard let r = shown() else { log("export MIDI: no reading on show (beep)"); NSSound.beep(); return }
            log("export MIDI")
            close()
            NSApp.activate(ignoringOtherApps: true)
            MidiExport.runPanel(for: r)
        }
        a.showRecents = {
            log("recent readings menu")
            PopupMenu.show(recents.readings.map { r in PopupMenu.Item(title: r.title) { showAgain(r) } }
                           + [.separator, PopupMenu.Item(title: "Clear Menu") { recents.clear() }])
        }
        a.openWindow = {
            log("open beat key (the window)")
            close()
            if !StatusItemController.bringWindowForward() { log("ERROR open beat key: no window to open") }
        }
        a.settings = { log("settings"); close(); SettingsOpener.open() }
        a.toggleHelp = { HelpSettings.shared.toggle(from: surface) }
        // the face's pin / unpin (SpellingSettings) and COLOR / REPORT, the app's way
        return a.pinning().appHouse()
    }
}

/// Listen to: System Audio (13+), the default input, or a device; a change while listening
/// starts over on the new source. The popover's and the window's SOURCE field.
enum SourceMenu {
    static func show(live: LiveController, extras: PocketExtras, close: @escaping () -> Void = {}) {
        let s = live.settings
        func pick(_ src: LiveSource) {
            if case .app(let id) = src { AppLog.log("listen source picked: app \(id)") }
            else { AppLog.log("listen source picked") }
            s.source = src
            extras.refresh(live: live)
            if live.state.isActive { live.start(why: "source changed") }
        }
        var items: [PopupMenu.Item] = []
        if LiveSource.systemAvailable {
            items.append(PopupMenu.Item(title: "System Audio", checked: s.source == .system) { pick(.system) })
        }
        items.append(PopupMenu.Item(title: "Default Input", checked: s.source == .input(uid: nil, channel: 0)) {
            pick(.input(uid: nil, channel: 0))
        })
        for d in InputDevice.all() {
            var on = false
            if case .input(let uid, _) = s.source, uid == d.uid { on = true }
            items.append(PopupMenu.Item(title: d.name, checked: on) { pick(.input(uid: d.uid, channel: 0)) })
        }
        items.append(.separator)
        if LiveSource.systemAvailable { items.append(addAppItem(source: s.source, pick: pick)) }
        items.append(PopupMenu.Item(title: "Channels and More…") { close(); SettingsOpener.open() })
        PopupMenu.show(items)
    }

    /// "Add App ▸": every open app (AudioApps), those playing now on top, then A-Z; picking one
    /// makes Listen hear only that app (LiveSource.app).
    static func addAppItem(source: LiveSource, pick: @escaping (LiveSource) -> Void) -> PopupMenu.Item {
        let list = AudioApps.current()
        func row(_ a: AudioApp) -> PopupMenu.Item {
            var on = false
            if case .app(let id) = source, id == a.bundleID { on = true }
            return PopupMenu.Item(title: a.name, checked: on) { pick(.app(bundleID: a.bundleID)) }
        }
        var subs = list.apps.prefix(list.playingCount).map(row)
        if list.playingCount > 0 && list.playingCount < list.apps.count { subs.append(.separator) }
        subs += list.apps.dropFirst(list.playingCount).map(row)
        if subs.isEmpty { subs = [PopupMenu.Item(title: "No Apps Open") {}] }
        var isApp = false
        if case .app = source { isApp = true }
        return PopupMenu.Item(title: "Add App", checked: isApp, submenu: subs)
    }
}

/// The small picture left of the menu-bar text: Beat Key's golden key with no reading, else the lamp.
enum MenuBarImage {
    static let side: CGFloat = 11

    /// The menu-bar key: gold with no reading, else the confidence lamp's colour (green locked,
    /// amber unsure, ...); `manual` = Manual Key Selection: white (no lamp), like the dial's white
    /// MANUAL. `side` is kept for callers sizing it; the key is 12 pt tall by default. `palette` = the
    /// display colour (the gold, the unsure lamp) and High Contrast (the manual white) in use.
    static func make(_ lamp: Lamp?, manual: Bool = false, side: CGFloat = 12, palette: Palette) -> NSImage? {
        if manual { return key(height: side, manual: true, palette: palette) }
        guard let lamp = lamp else { return key(height: side, palette: palette) }
        return key(height: side, color: lamp.nsColor(palette.accent), palette: palette)
    }

    /// The key's size at `height` (the item's fixed width counts it).
    static func size(height: CGFloat) -> NSSize { NSSize(width: (height * 1.75).rounded(), height: height) }

    /// Beat Key's golden key (KeyGlyphShape: the app icon's dial head and toothed shaft): amber on
    /// a dark menu bar, a deeper gold on a light one, so it is findable either way.
    /// `manual` = the Manual Key Selection's white; a light menu bar can't show white, so there it
    /// is the bar's own near-black ink (still neutral, no lamp colour).
    static func key(height: CGFloat = 12, color: NSColor? = nil, manual: Bool = false, palette: Palette) -> NSImage {
        let size = MenuBarImage.size(height: height)
        let img = NSImage(size: size, flipped: true) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let dark = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            // the display colour (amber unless COLOR picked another); a deeper shade on a light bar
            let a = palette.accent
            let gold = manual ? MenuBarImage.manualInk(dark: dark, palette: palette) : color ?? (dark ? a.nsColor
                            : a == .amber ? NSColor(srgbRed: 168 / 255, green: 104 / 255, blue: 0, alpha: 1)
                            : Accent(a.r * 0.66, a.g * 0.6, a.b * 0.5).nsColor)
            ctx.addPath(KeyGlyphShape().path(in: rect.insetBy(dx: 0.25, dy: 0.25)).cgPath)
            ctx.setFillColor(gold.cgColor)
            ctx.fillPath(using: .evenOdd)
            return true
        }
        img.isTemplate = false
        img.accessibilityDescription = Brand.name
        return img
    }
}

extension MenuBarImage {
    /// The manual key's colour: the manual white (palette.manualWhite) on a dark bar, near black on
    /// a light one.
    static func manualInk(dark: Bool, palette: Palette) -> NSColor {
        dark ? (NSColor(palette.manualWhite).usingColorSpace(.sRGB) ?? .white)
            : NSColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
    }
}

/// The popover's own live values: the clipboard link and the source name (Core Audio is asked
/// when the popover opens, not on every redraw).
final class PocketExtras: ObservableObject {
    @Published var sourceName = ""

    func refresh(live: LiveController?) {
        if let l = live { sourceName = l.state.isActive ? l.sourceName : l.settings.sourceName(devices: InputDevice.all()) }
    }
}

struct PocketContainer: View {
    @ObservedObject var engine: Engine
    @ObservedObject var model: FaceplateModel
    @ObservedObject var live: LiveController
    @ObservedObject var tuning: TuningSettings
    @ObservedObject var recents: RecentStore
    @ObservedObject var display: DisplaySettings
    @ObservedObject var shortcuts: ShortcutStore
    @ObservedObject var extras: PocketExtras
    @ObservedObject private var spelling = SpellingSettings.shared
    @ObservedObject private var watcher = DAWWatcher.shared
    @ObservedObject private var help = HelpSettings.shared
    @ObservedObject private var mini = MiniController.shared
    @ObservedObject private var accent = AccentSettings.shared
    @ObservedObject private var keySound = KeySoundSettings.shared
    @ObservedObject private var downloadFormat = DownloadFormatSettings.shared
    @ObservedObject private var sendNotice = SendNotice.shared
    @State private var fieldFocused = false
    let actions: PocketActions
    let onSize: (CGSize) -> Void
    @State private var dropTargeted = false

    var body: some View {
        PocketView(state: state, url: $model.url, fieldFocused: $fieldFocused, actions: actions)
            .paletteRoot(display: display)
            .environment(\.liveLevel, live.meter)
            .acceptsFileDrops(via: "pocket", isTargeted: $dropTargeted)
            .fixedSize()
            .background(GeometryReader { g in Color.clear.preference(key: PocketSizeKey.self, value: g.size) })
            .onPreferenceChange(PocketSizeKey.self, perform: onSize)
    }

    private var state: PocketState {
        var s = PocketState.make(engine: engine, model: model, live: live, tuning: tuning, recents: recents, display: display,
                                 shortcuts: shortcuts, extras: extras, spelling: spelling, daw: watcher.target?.name,
                                 sendNotice: sendNotice.line)
        s.dropTargeted = dropTargeted
        s.miniOpen = mini.isOpen
        s.colorOpen = accent.panelOpen
        return s
    }
}

extension PocketState {
    /// Everything both surfaces draw, from the app's objects: one derivation for the popover and
    /// the window (the window then puts its own readout in, for the drag-hover highlight).
    @MainActor
    static func make(engine: Engine, model: FaceplateModel, live: LiveController, tuning: TuningSettings,
                     recents: RecentStore, display: DisplaySettings, shortcuts: ShortcutStore, extras: PocketExtras,
                     spelling: SpellingSettings, daw: String?, help: HelpSettings = .shared,
                     downloadFormat: DownloadFormat = DownloadFormatSettings.shared.format,
                     keySound: KeySoundSettings = .shared, sendNotice: SendNotice.Line? = nil) -> PocketState {
        var s = PocketState()
        let readout = Faceplate.readout(engine.state, live: live.state, liveSource: live.sourceName, page: model.pager,
                                        factor: model.tempoFactor, lastAction: model.lastAction, note: engine.note,
                                        reference: tuning.reference,
                                        onCycleTempo: { [model] in model.tempoFactor = model.tempoFactor.next },
                                        held: live.isHeld, liveNotice: live.isHeld ? live.heldNote : live.notice)
        s.readout = Faceplate.noticed(readout, sendNotice)
        s.listening = live.state.isActive
        s.source = live.state.isActive ? live.sourceName : extras.sourceName
        s.level = live.level
        s.url = model.url
        s.busy = engine.state.isBusy
        s.needsLogin = Faceplate.loginPrompt(engine.state, url: model.url) != nil
        s.daw = daw
        s.recents = recents.readings
        s.newSongKeys = shortcuts.shortcut(.newSong)?.display
        s.held = live.isHeld
        s.holdKeys = shortcuts.shortcut(.hold)?.display
        s.advanced = display.advanced
        s.harmony = HarmonyPrefs(display)
        s.help = help.isOn
        s.downloadFormat = downloadFormat
        s.status = keySound.problem.flatMap { p in p.lcd.map { FaceStatus(text: $0, kind: .error, detail: p.message) } }
        return s
    }
}

private struct PocketSizeKey: PreferenceKey {
    static var defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) { value = nextValue() }
}

/// A small NSMenu popped up at the mouse, for pickers inside the popover (a SwiftUI Menu on
/// macOS 12 flattens its label to plain text).
enum PopupMenu {
    struct Item {
        var title: String
        var checked = false
        var action: (() -> Void)?
        /// A parent item: opens these as a submenu (no action of its own).
        var submenu: [Item]?
        static let separator = Item(title: "", action: nil)
        init(title: String, checked: Bool = false, action: (() -> Void)?) {
            self.title = title; self.checked = checked; self.action = action
        }
        init(title: String, checked: Bool = false, submenu: [Item]) {
            self.title = title; self.checked = checked; self.submenu = submenu
        }
    }

    private final class Target: NSObject {
        let run: () -> Void
        init(_ run: @escaping () -> Void) { self.run = run }
        @objc func fire() { run() }
    }

    static func menu(_ items: [Item]) -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        for it in items {
            if let sub = it.submenu {
                let mi = NSMenuItem(title: it.title, action: nil, keyEquivalent: "")
                mi.state = it.checked ? .on : .off
                mi.submenu = menu(sub)
                m.addItem(mi)
                continue
            }
            guard let act = it.action else { m.addItem(.separator()); continue }
            let mi = NSMenuItem(title: it.title, action: #selector(Target.fire), keyEquivalent: "")
            let t = Target(act)
            mi.target = t
            mi.representedObject = t   // the item keeps its target alive
            mi.state = it.checked ? .on : .off
            m.addItem(mi)
        }
        return m
    }

    static func show(_ items: [Item]) {
        menu(items).popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}
