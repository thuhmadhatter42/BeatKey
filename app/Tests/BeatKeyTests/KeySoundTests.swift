import AVFoundation
import Foundation
import XCTest
@testable import BeatKey

enum OfflineVoice {
    static func defaults() -> UserDefaults {
        let n = TestPrefs.name("key-sound-")
        let d = UserDefaults(suiteName: n)!
        d.removePersistentDomain(forName: n)
        return d
    }

    static func voice(_ sound: KeySound, settings: KeySoundSettings) throws -> AVAudioUnitMIDIInstrument {
        var got: Swift.Result<AVAudioUnitMIDIInstrument, Error>?
        let done = XCTestExpectation(description: "voice for \(sound.title)")
        NoteSynth.makeVoice(sound, settings: settings) { got = $0; done.fulfill() }
        XCTAssertEqual(XCTWaiter().wait(for: [done], timeout: 30), .completed)
        return try XCTUnwrap(got).get()
    }

    static func render(_ sound: KeySound, settings: KeySoundSettings = KeySoundSettings(defaults: defaults())) throws -> [Float] {
        let v = try voice(sound, settings: settings)
        let e = AVAudioEngine()
        e.attach(v)
        e.connect(v, to: e.mainMixerNode, format: nil)
        let f = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2))
        try e.enableManualRenderingMode(.offline, format: f, maximumFrameCount: 4096)
        try e.start()
        defer { e.stop() }
        v.startNote(60, withVelocity: 90, onChannel: 0)
        let b = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 4096))
        var out: [Float] = []
        for _ in 0..<4 {
            _ = try e.renderOffline(4096, to: b)
            out += UnsafeBufferPointer(start: try XCTUnwrap(b.floatChannelData)[0], count: Int(b.frameLength))
        }
        return out
    }
}

final class KeySoundTests: XCTestCase {
    private func defaults() -> UserDefaults { OfflineVoice.defaults() }

    private func code(_ s: String) -> UInt32 { s.utf8.reduce(0) { $0 << 8 | UInt32($1) } }

    private func instrument(_ name: String, _ maker: String, _ sub: String) -> AUInstrument {
        AUInstrument(type: code("aumu"), subType: code(sub), manufacturer: code(String(maker.prefix(4)).padding(toLength: 4, withPad: "x", startingAt: 0)),
                     name: name, maker: maker)
    }

    private var serum: AUInstrument { instrument("Serum 2", "Xfer Records", "XfS2") }

    private func catalog(_ list: [AUInstrument]) -> InstrumentCatalog { InstrumentCatalog { list } }

    private func capture(_ body: () throws -> Void) rethrows -> [String] {
        var lines: [String] = []
        AppLog.sink = { lines.append($0) }
        defer { AppLog.sink = nil }
        try body()
        return lines
    }

    func testThreeSoundsWithTheirNamesAndPrograms() {
        XCTAssertEqual(KeySound.builtIn.map { $0.title }, ["Piano", "Rhodes", "Electric Piano Alt"])
        XCTAssertEqual(KeySound.builtIn.map { $0.detail },
                       ["program 0, bank Piano 1", "program 4, bank 60's E.Piano", "program 5, bank E.Piano 2"])
        XCTAssertEqual(KeySound.builtIn.map { $0.source }, [
            .gm(program: 0, bankLSB: 0, bankName: "Piano 1"),
            .gm(program: 4, bankLSB: 24, bankName: "60's E.Piano"),
            .gm(program: 5, bankLSB: 0, bankName: "E.Piano 2")])
        XCTAssertEqual(Set(KeySound.builtIn.map { $0.id }).count, 3)
    }

    func testPianoIsTheDefaultAndOnlyKnownValuesStick() {
        let d = defaults()
        XCTAssertEqual(KeySoundSettings(defaults: d).sound, .piano)
        d.set("organ", forKey: KeySoundSettings.key)
        XCTAssertEqual(KeySoundSettings(defaults: d).sound, .piano)
    }

    func testTheChoiceIsStoredAndReadBack() {
        let d = defaults()
        let s = KeySoundSettings(defaults: d)
        s.set(.rhodes, from: "test")
        XCTAssertEqual(KeySoundSettings.saved(defaults: d), .rhodes)
        XCTAssertEqual(KeySoundSettings(defaults: d).sound, .rhodes)
        XCTAssertEqual(d.string(forKey: KeySoundSettings.key), "rhodes")
        s.set(.electricPianoAlt, from: "test")
        XCTAssertEqual(KeySoundSettings(defaults: d).sound, .electricPianoAlt)
    }

    func testInstrumentsAreListedByMakerThenName() {
        let stub = catalog([
            instrument("Serum 2", "Xfer Records", "XfS2"), instrument("Pigments", "Arturia", "Pigm"),
            instrument("DLSMusicDevice", "Apple", "dls "), instrument("Analog Lab V", "Arturia", "ALab"),
            instrument("Serum", "Xfer Records", "XfsX"), instrument("mini V3", "Arturia", "Min3"),
            instrument("AUSampler", "Apple", "samp")])
        XCTAssertEqual(stub.list().map { "\($0.maker)/\($0.name)" }, [
            "Apple/AUSampler", "Apple/DLSMusicDevice", "Arturia/Analog Lab V", "Arturia/mini V3", "Arturia/Pigments",
            "Xfer Records/Serum", "Xfer Records/Serum 2"])
        XCTAssertEqual(stub.byMaker().map { $0.maker }, ["Apple", "Arturia", "Xfer Records"])
        XCTAssertEqual(stub.byMaker().map { $0.instruments.count }, [2, 3, 2])
        XCTAssertTrue(stub.isInstalled(serum))
        XCTAssertFalse(catalog([]).isInstalled(serum))
        XCTAssertTrue(catalog([]).byMaker().isEmpty)
    }

    func testAnInstrumentIsNamedByItsComponentCodes() {
        let s = KeySound.instrument(serum)
        XCTAssertEqual(s.id, "au:61756d75-58665332-58666572")
        XCTAssertEqual(s.title, "Serum 2")
        XCTAssertEqual(s.detail, "Audio Unit Serum 2 by Xfer Records")
        XCTAssertEqual(s.instrument?.componentDescription.componentSubType, code("XfS2"))
        XCTAssertNil(KeySound.piano.instrument)
    }

    func testTheChosenInstrumentAndItsSoundSurviveARelaunch() throws {
        let d = defaults()
        let s = KeySoundSettings(defaults: d, catalog: catalog([serum]))
        s.set(.instrument(serum), from: "test")
        let state: [String: Any] = ["name": "Big Pad", "data": Data([1, 2, 3, 250]), "Processor State": ["cutoff": 0.25]]
        let bytes = try PropertyListSerialization.data(fromPropertyList: state, format: .binary, options: 0).count
        XCTAssertEqual(capture { s.keep(state, for: serum) },
                       ["[KeySound] key player: kept the sound of Serum 2 by Xfer Records (\(bytes) bytes)"])
        XCTAssertTrue(capture { s.keep(state, for: serum) }.isEmpty, "an unchanged sound is not written again")

        let again = KeySoundSettings(defaults: d, catalog: catalog([serum]))
        XCTAssertEqual(again.sound, .instrument(serum))
        XCTAssertNil(again.problem)
        let back = try XCTUnwrap(again.state(for: serum))
        XCTAssertEqual(back as NSDictionary, state as NSDictionary)
        XCTAssertNil(again.state(for: instrument("Pigments", "Arturia", "Pigm")))
    }

    func testAMissingInstrumentIsLoggedFlaggedAndSilent() throws {
        let d = defaults()
        KeySoundSettings(defaults: d, catalog: catalog([serum])).set(.instrument(serum), from: "test")
        var gone: KeySoundSettings?
        let log = capture { gone = KeySoundSettings(defaults: d, catalog: catalog([])) }
        let s = try XCTUnwrap(gone)
        XCTAssertEqual(log, ["[KeySound] ERROR key player: Serum 2 by Xfer Records is not installed. The key player is silent until you pick another sound."])
        XCTAssertEqual(s.sound, .instrument(serum), "the choice is kept, never swapped for the piano")
        XCTAssertEqual(s.problem, .missing(serum))
        XCTAssertEqual(s.problem?.rowValue, "Serum 2 (missing)")
        XCTAssertEqual(s.problem?.lcd, "KEY PLAYER SILENT · Serum 2 MISSING")
        XCTAssertEqual(s.problem?.silent, true)

        let synth = NoteSynth(settings: s)
        synth.noteOn(60, velocity: 90)
        synth.play([60, 64, 67], seconds: 0.1)
        synth.prepare()
        XCTAssertNil(synth.voice, "nothing loads, nothing plays")
        XCTAssertNil(synth.voiced)
        synth.noteOff(60)
        synth.stop()

        s.set(.piano, from: "test")
        XCTAssertNil(s.problem)
    }

    func testAnInstrumentThatWillNotOpenIsLoggedFlaggedAndSilent() {
        let ghost = instrument("Ghost Synth", "Nobody", "Gh0s")
        let s = KeySoundSettings(defaults: defaults(), catalog: catalog([ghost]))
        s.set(.instrument(ghost), from: "test")
        let synth = NoteSynth(settings: s)
        var lines: [String] = []
        AppLog.sink = { lines.append($0) }
        defer { AppLog.sink = nil }
        synth.prepare()
        let flagged = expectation(for: NSPredicate { _, _ in s.problem != nil }, evaluatedWith: nil)
        wait(for: [flagged], timeout: 30)
        guard case .wontLoad(let i, let reason)? = s.problem else { return XCTFail("not flagged: \(String(describing: s.problem))") }
        XCTAssertEqual(i, ghost)
        XCTAssertFalse(reason.isEmpty)
        XCTAssertEqual(s.problem?.lcd, "KEY PLAYER SILENT · Ghost Synth WON'T LOAD")
        XCTAssertEqual(lines.filter { $0.contains("ERROR key player: Ghost Synth by Nobody would not load") }.count, 1)
        XCTAssertNil(synth.voice)
        synth.noteOn(60, velocity: 90)
        XCTAssertNil(synth.voice)
        synth.stop()
    }

    private func dls() throws -> AUInstrument {
        try XCTUnwrap(InstrumentCatalog.system.list().first { $0.maker == "Apple" && $0.name == "DLSMusicDevice" },
                      "Apple's DLSMusicDevice is on every Mac")
    }

    func testApplesDLSSynthIsListedAndPlaysOfflineThroughTheInstrumentPath() throws {
        let i = try dls()
        XCTAssertEqual(i.type, kAudioUnitType_MusicDevice)
        let settings = KeySoundSettings(defaults: defaults())
        let v = try OfflineVoice.voice(.instrument(i), settings: settings)
        XCTAssertFalse(v.auAudioUnit.isLoadedInProcess, "instruments open in their own process")
        let out = try OfflineVoice.render(.instrument(i), settings: settings)
        XCTAssertEqual(out.count, 4 * 4096)
        XCTAssertGreaterThan(out.map(abs).max() ?? 0, 0.001)
    }

    func testAKeptSoundIsRestoredWhenTheInstrumentOpensAgain() throws {
        let i = try dls()
        let d = defaults()
        let settings = KeySoundSettings(defaults: d, catalog: catalog([i]))
        settings.set(.instrument(i), from: "test")
        let first = try OfflineVoice.voice(.instrument(i), settings: settings)
        try first.auAudioUnit.allocateRenderResources()
        let p = try XCTUnwrap(first.auAudioUnit.parameterTree?.allParameters.first {
            $0.maxValue > $0.minValue && $0.flags.contains(.flag_IsWritable)
        })
        let moved = p.minValue + (p.maxValue - p.minValue) * 0.25
        XCTAssertNotEqual(p.value, moved)
        p.value = moved
        settings.keep(try XCTUnwrap(first.auAudioUnit.fullStateForDocument), for: i)

        let second = try OfflineVoice.voice(.instrument(i), settings: KeySoundSettings(defaults: d, catalog: catalog([i])))
        try second.auAudioUnit.allocateRenderResources()
        let q = try XCTUnwrap(second.auAudioUnit.parameterTree?.parameter(withAddress: p.address))
        XCTAssertEqual(q.value, moved, accuracy: 0.0001)
        first.auAudioUnit.deallocateRenderResources()
        second.auAudioUnit.deallocateRenderResources()
    }

    func testTheEditorWindowTakesTheInstrumentsOwnSize() {
        XCTAssertEqual(InstrumentEditor.size(preferred: NSSize(width: 900, height: 560), view: NSSize(width: 10, height: 10)),
                       NSSize(width: 900, height: 560))
        XCTAssertEqual(InstrumentEditor.size(preferred: .zero, view: NSSize(width: 700, height: 400)), NSSize(width: 700, height: 400))
        XCTAssertEqual(InstrumentEditor.size(preferred: .zero, view: .zero), InstrumentEditor.fallbackSize)
        XCTAssertEqual(InstrumentEditor.title(serum), "Serum 2 · Xfer Records")
    }
}
