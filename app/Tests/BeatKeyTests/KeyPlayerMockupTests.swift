import AppKit
import AudioToolbox
import SwiftUI
import XCTest
@testable import BeatKey

final class KeyPlayerMockupTests: XCTestCase {
    private func folder() throws -> URL {
        guard let dir = ProcessInfo.processInfo.environment["BEATKEY_MOCKUP_DIR"] else {
            throw XCTSkip("set BEATKEY_MOCKUP_DIR to write the key player mockups")
        }
        let out = URL(fileURLWithPath: dir)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        return out
    }

    private func serum() -> AUInstrument {
        InstrumentCatalog.system.list().first { $0.name == "Serum 2" }
            ?? AUInstrument(type: kAudioUnitType_MusicDevice, subType: 1, manufacturer: 1, name: "Serum 2", maker: "Xfer Records")
    }

    @MainActor
    private func write<V: View>(_ view: V, _ name: String, to out: URL) throws {
        let host = NSHostingView(rootView: view.environment(\.palette, Palette(accent: .amber)).environment(\.colorScheme, .dark))
        let size = host.fittingSize
        let win = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: .darkAqua)
        win.contentView = host
        host.frame = NSRect(origin: .zero, size: size)
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: out.appendingPathComponent("\(name).png"))
        print("KEYPLAYER-MOCKUP \(name) \(size)")
    }

    private func settings(_ sound: KeySound, installed: [AUInstrument]) -> KeySoundSettings {
        let n = TestPrefs.name("keyplayer-mockup-")
        let d = UserDefaults(suiteName: n)!
        d.removePersistentDomain(forName: n)
        KeySoundSettings(defaults: d, catalog: InstrumentCatalog { installed }).set(sound, from: "mockup")
        return KeySoundSettings(defaults: d, catalog: InstrumentCatalog { installed })
    }

    @MainActor
    func testRenderSoundMenuWithInstruments() throws {
        let out = try folder()
        let s = serum()
        let makers = InstrumentCatalog.system.byMaker()
        let group = KeyPlayerGroup(settings: settings(.instrument(s), installed: [s]), catalog: .system, pick: { _ in }, edit: {})
            .frame(width: 420)
        let view = HStack(alignment: .top, spacing: 0) {
            group.padding(Theme.S.xl)
            MenuMock(current: s, makers: makers, open: s.maker).padding(.top, 52)
        }
        .padding(.trailing, Theme.S.xl)
        .background(Plate.backdrop.color)
        try write(view, "keyplayer-au-mockup-menu", to: out)
    }

    @MainActor
    func testRenderMissingInstrument() throws {
        let out = try folder()
        Pocket.snapshot = true
        defer { Pocket.snapshot = false }
        let s = serum()
        let gone = settings(.instrument(s), installed: [])
        let group = KeyPlayerGroup(settings: gone, catalog: InstrumentCatalog { [] }, pick: { _ in }, edit: {}).frame(width: 420)
        var face = PocketState()
        face.source = "System Audio"
        face.status = gone.problem.flatMap { p in p.lcd.map { FaceStatus(text: $0, kind: .error, detail: p.message) } }
        try write(group.padding(Theme.S.xl).background(Plate.backdrop.color), "keyplayer-au-mockup-missing", to: out)
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        let lcd = ImageRenderer(content: FaceplateFace(state: face, picked: [], url: .constant(""), fieldFocused: .constant(false),
                                                       pickFocused: .constant(false)).environment(\.colorScheme, .dark))
        lcd.scale = 2
        let cg = try XCTUnwrap(lcd.cgImage)
        try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
            .write(to: out.appendingPathComponent("keyplayer-au-mockup-missing-lcd.png"))
    }

    @MainActor
    func testRenderEditorWindow() throws {
        let out = try folder()
        let s = serum()
        try write(EditorMock(title: InstrumentEditor.title(s), name: s.name).padding(Theme.S.xl).background(Color(white: 0.3)),
                  "keyplayer-au-mockup-editor", to: out)
    }
}

private struct MenuMock: View {
    let current: AUInstrument
    let makers: [InstrumentMaker]
    let open: String

    var body: some View {
        HStack(alignment: .top, spacing: -4) {
            panel {
                ForEach(KeySound.builtIn, id: \.id) { row($0.title, checked: false) }
                Divider().padding(.vertical, 4)
                Text("Instruments").font(.system(size: 11, weight: .semibold)).foregroundColor(Color(white: 0.55))
                    .padding(.horizontal, 22).frame(height: 20)
                ForEach(makers) { m in row(m.maker, checked: false, submenu: true, lit: m.maker == open) }
            }
            if let m = makers.first(where: { $0.maker == open }) {
                panel { ForEach(m.instruments, id: \.id) { row($0.name, checked: $0.id == current.id) } }
                    .padding(.top, offset(of: m))
            }
        }
    }

    private func offset(of m: InstrumentMaker) -> CGFloat {
        let above: Int = KeySound.builtIn.count + (makers.firstIndex(of: m) ?? 0)
        return CGFloat(5 + 9 + 20 + above * 22)
    }

    private func panel<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 0) { c() }
            .padding(5)
            .frame(width: 220, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(white: 0.17)))
            .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color(white: 0.32), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.5), radius: 10, y: 5)
    }

    private func row(_ title: String, checked: Bool, submenu: Bool = false, lit: Bool = false) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).opacity(checked ? 1 : 0).frame(width: 12)
            Text(title).font(.system(size: 13)).lineLimit(1)
            Spacer(minLength: 0)
            if submenu { Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)) }
        }
        .foregroundColor(.white.opacity(0.92))
        .padding(.horizontal, 6).frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 4).fill(lit ? Color.accentColor : .clear))
    }
}

private struct EditorMock: View {
    let title: String
    let name: String

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(.white.opacity(0.85))
                HStack(spacing: 8) {
                    Circle().fill(Color(red: 1, green: 0.37, blue: 0.34)).frame(width: 12, height: 12)
                    Circle().fill(Color(red: 1, green: 0.74, blue: 0.18)).frame(width: 12, height: 12)
                    Circle().fill(Color(white: 0.35)).frame(width: 12, height: 12)
                    Spacer()
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 28)
            .background(Color(white: 0.2))
            ZStack {
                Color(white: 0.09)
                VStack(spacing: 8) {
                    Text(name.uppercased()).font(.system(size: 22, weight: .heavy)).foregroundColor(.white.opacity(0.75))
                    Text("the instrument's own window: presets, knobs, its own look")
                        .font(.system(size: 12)).foregroundColor(.white.opacity(0.45))
                }
            }
            .frame(width: 640, height: 400)
        }
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(white: 0.4), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.5), radius: 18, y: 8)
    }
}
