import Foundation
import XCTest
@testable import BeatKey

final class KeySoundTests: XCTestCase {
    private func defaults() -> UserDefaults {
        let n = TestPrefs.name("key-sound-")
        let d = UserDefaults(suiteName: n)!
        d.removePersistentDomain(forName: n)
        return d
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
}
