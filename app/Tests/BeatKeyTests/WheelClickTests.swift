import AppKit
import SwiftUI
import XCTest
@testable import BeatKey

private final class OffscreenWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
    var pretendKey = true
    override var isKeyWindow: Bool { pretendKey }
    override func constrainFrameRect(_ r: NSRect, to screen: NSScreen?) -> NSRect { r }
}

@MainActor
final class WheelClickTests: XCTestCase {
    private func pump(_ t: TimeInterval = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }

    private func host<V: View>(_ view: V, size: CGSize, titled: Bool) -> (NSWindow, NSView) {
        _ = NSApplication.shared
        let h = NSHostingView(rootView: view)
        let w = OffscreenWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
                                styleMask: titled ? [.titled, .fullSizeContentView] : [.borderless],
                                backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.alphaValue = 0
        w.titlebarAppearsTransparent = true
        w.contentView = h
        w.orderFrontRegardless()
        pump(0.5)
        return (w, h)
    }

    private func trackers(_ v: NSView) -> [MouseTracker.TrackView] {
        (v as? MouseTracker.TrackView).map { [$0] } ?? v.subviews.flatMap(trackers)
    }

    private func event(_ type: NSEvent.EventType, _ p: NSPoint, _ w: NSWindow) -> NSEvent {
        NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                           windowNumber: w.windowNumber, context: nil, eventNumber: 0,
                           clickCount: type == .mouseMoved ? 0 : 1, pressure: type == .leftMouseDown ? 1 : 0)!
    }

    private func click(_ w: NSWindow, _ p: NSPoint, human: Bool, hover: [MouseTracker.TrackView]) {
        if human {
            for dx in [6.0, 3.0, 0.0] {
                let q = NSPoint(x: p.x + dx, y: p.y)
                let e = event(.mouseMoved, q, w)
                w.sendEvent(e)
                hover.forEach { if $0.bounds.contains($0.convert(q, from: nil)) { $0.mouseMoved(with: e) } }
                pump()
            }
            pump(0.3)
        }
        w.sendEvent(event(.leftMouseDown, p, w))
        pump(human ? 0.1 : 0.05)
        w.sendEvent(event(.leftMouseUp, p, w))
        pump(0.2)
    }

    private func cmPoint(_ wheel: NSView) -> NSPoint {
        let r = (KeyWheel.innerRadius + KeyWheel.middleRadius) / 2
        return wheel.convert(NSPoint(x: KeyWheel.side / 2 - r, y: KeyWheel.side / 2), to: nil)
    }

    private func run(_ name: String, app: Bool, human: Bool, moved: Bool = false, focus: Bool = false,
                     song: Bool = false, key: Bool = true) throws {
        let spelling = SpellingSettings.shared
        spelling.manualKey = nil
        defer { spelling.manualKey = nil }
        let display = DisplaySettings(defaults: UserDefaults(suiteName: TestPrefs.name("wheel-"))!)
        display.advanced = true
        let surface: FaceSurface = app ? .app : .plugin
        let size = FaceplateFace.size(surface, advanced: true)
        var chosen: [String] = []
        let w: NSWindow, h: NSView
        if app {
            let engine = Engine(runtime: Runtime(root: URL(fileURLWithPath: "/R/runtime"), arch: "arm64",
                                                 support: URL(fileURLWithPath: "/S/BeatKey"), osMajor: 14),
                                jobs: FakeLauncher())
            let model = FaceplateModel()
            let tuning = TuningSettings()
            let recents = RecentStore(defaults: UserDefaults(suiteName: TestPrefs.name("wheel-"))!)
            let extras = PocketExtras()
            let live = LiveController(settings: LiveSettings(defaults: UserDefaults(suiteName: TestPrefs.name("wheel-"))!,
                                                             systemAvailable: true),
                                      launch: { _, _, _ in LiveTests.FakePipe() })
            let actions = PocketActions.wired(surface: "window", engine: engine, model: model, live: live, tuning: tuning,
                                              recents: recents, extras: extras, toggleListening: {}, newSong: {},
                                              toggleHold: {}, showAgain: { _ in })
            let view = FaceplateView(engine: engine, model: model, login: YouTubeSession(), tuning: tuning, live: live,
                                     display: display, recents: recents, shortcuts: ShortcutStore(), extras: extras,
                                     actions: actions)
            model.fieldFocused = focus
            if song {
                engine.state = .analyzed([Result(file: URL(fileURLWithPath: "/a/bktest.wav"), name: "bktest.wav", bpm: "120.0",
                                                 keys: [("Eb", 42), ("Ab", 24), ("Cm", 11)])])
            }
            (w, h) = host(view, size: size, titled: true)
        } else {
            var state = PocketState()
            state.surface = .plugin
            state.advanced = true
            var actions = PocketActions()
            actions.pinKey = { k, _, _ in chosen.append(k) }
            (w, h) = host(FaceplateFace(state: state, picked: [], url: .constant(""), fieldFocused: .constant(false),
                                        pickFocused: .constant(false), actions: actions,
                                        files: FaceplateFace.FileActions(openAudio: {}, find: {})),
                          size: size, titled: false)
        }
        defer { w.orderOut(nil); w.contentView = nil }
        (w as? OffscreenWindow)?.pretendKey = key
        let all = trackers(h)
        let wheel = try XCTUnwrap(all.first { abs($0.bounds.width - KeyWheel.side) < 1 && abs($0.bounds.height - KeyWheel.side) < 1 })
        let p = cmPoint(wheel)
        if moved {
            let e = event(.mouseMoved, p, w)
            w.sendEvent(e)
            all.forEach { if $0.bounds.contains($0.convert(p, from: nil)) { $0.mouseMoved(with: e) } }
        }
        click(w, p, human: human, hover: all)
        let got = app ? spelling.manualKey.map { KeyChoice.keyName($0.pitchClass, minor: $0.minor) } : chosen.first
        XCTAssertEqual(got, "Cm", name)
    }

    func testAppQuick() throws { try run("app quick", app: true, human: false) }
    func testAppHuman() throws { try run("app human", app: true, human: true) }
    func testPlugQuick() throws { try run("plugin quick", app: false, human: false) }
    func testAppSong() throws { try run("app song", app: true, human: false, moved: true, focus: true, song: true) }

    func testHandShowsOverTheWheelAndLeavesWithThePointer() throws {
        var actions = PocketActions()
        actions.pinKey = { _, _, _ in }
        let (w, h) = host(HarmonyPanel.wheel(PocketState(), actions: actions),
                          size: CGSize(width: KeyWheel.side, height: KeyWheel.side), titled: false)
        defer { w.orderOut(nil); w.contentView = nil }
        let t = try XCTUnwrap(trackers(h).first)
        let before = NSCursor.current
        t.mouseMoved(with: event(.mouseMoved, cmPoint(t), w))
        pump()
        XCTAssertEqual(NSCursor.current, .pointingHand)
        t.mouseExited(with: event(.mouseMoved, NSPoint(x: -5, y: -5), w))
        pump()
        XCTAssertEqual(NSCursor.current, before)
    }

    func testOneHandForTheWholeWheel() {
        XCTAssertEqual(KeyWheel.handChange(from: nil, to: 6), true)
        XCTAssertNil(KeyWheel.handChange(from: 6, to: 19))
        XCTAssertEqual(KeyWheel.handChange(from: 19, to: nil), false)
        XCTAssertNil(KeyWheel.handChange(from: nil, to: nil))
    }

    func testNoSectionCarriesItsOwnHoverArea() throws {
        let src = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/BeatKey/Face/HarmonyView.swift")
        let text = try String(contentsOf: src, encoding: .utf8)
        let from = try XCTUnwrap(text.range(of: "private struct KeyWheelSection"))
        let to = try XCTUnwrap(text.range(of: "private struct KeyWheelPress"))
        let section = text[from.lowerBound..<to.lowerBound]
        XCTAssertFalse(section.contains("pointingHand"))
        XCTAssertFalse(section.contains("onHover"))
    }
}
