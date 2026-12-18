import BeatKeyShared
import XCTest
@testable import BeatKey

final class PluginRenderTests: XCTestCase {
    private let dir = "/S/Audio Files/"

    private func clip(_ full: String, _ root: String, _ file: String, _ start: Int = 0, _ end: Int = 960000, type: String = "ClipType_Audio") -> [String: Any] {
        ["clip_full_name": full, "clip_root_name": root, "file_id": file, "clip_type": type,
         "src_start_point": ["time_type": "BTType_Samples", "position": start], "src_end_point": ["time_type": "BTType_Samples", "position": end]]
    }

    private var proToolsAfterRender: [String: Any] {
        ["clip_list": [
            clip("bk-render-src-120C_01-01.L", "bk-render-src-120C_01-01", "f2", 96000, 864000),
            clip("bk-render-src-120C_01-01.R", "bk-render-src-120C_01-01", "f2", 96000, 864000),
            clip("bk-render-src-120C_01.L", "bk-render-src-120C_01", "f2"),
            clip("bk-render-src-120C_01.R", "bk-render-src-120C_01", "f2"),
            clip("bk-render-src.L", "bk-render-src", "f1", 0, 768000),
            clip("Keys-01", "Keys-01", "", type: "ClipType_Midi"),
        ]]
    }

    func testTheMessageCarriesOnlyTheEnding() {
        XCTAssertEqual(PluginRender.decode(PluginRender.userInfo(suffix: "120C")).suffix, "120C")
        XCTAssertNotNil(PluginRender.decode(["proto": 2, "suffix": "120C"]).refusal)
        XCTAssertNotNil(PluginRender.decode(["proto": 1, "suffix": ""]).refusal)
        XCTAssertNotNil(PluginRender.decode(nil).refusal)
    }

    func testOnlyTheWholeFileClipOfThisRenderIsRenamed() {
        let files = ["f1": dir + "bk-render-src.wav", "f2": dir + "bk-render-src-BeatKey_01.wav"]
        let due = PTSLRenderName.toRename(clips: PTSLRenderName.clips(proToolsAfterRender), files: files, suffix: "120C")
        XCTAssertEqual(due, [PTSLRenderName.Clip(root: "bk-render-src-120C_01", fileID: "f2", start: 0, end: 960000)])
    }

    func testAWholeFileClipProToolsNumberedToDodgeANameIsStillFound() {
        let list = PTSLRenderName.clips(["clip_list": [
            clip("bk-render-src-120C_04.L", "bk-render-src-120C_04", "f4"),
            clip("bk-render-src-120C_04-01.L", "bk-render-src-120C_04-01", "f4", 96000, 864000),
            clip("bk-render-src-120C_04-02.L", "bk-render-src-120C_04-02", "f5"),
            clip("bk-render-src-120C_04-03.L", "bk-render-src-120C_04-03", "f5", 96000, 864000),
        ]])
        let files = ["f4": dir + "bk-render-src-120C_04.wav", "f5": dir + "bk-render-src-BeatKey_04.wav"]
        XCTAssertEqual(PTSLRenderName.toRename(clips: list, files: files, suffix: "120C").map(\.root), ["bk-render-src-120C_04-02"])
    }

    func testOnlyFilesProToolsNamedAfterBeatKeyAreTouched() {
        let list = PTSLRenderName.clips(["clip_list": [clip("Gtr-120C_01.L", "Gtr-120C_01", "f9")]])
        XCTAssertTrue(PTSLRenderName.toRename(clips: list, files: ["f9": dir + "Take 3.wav"], suffix: "120C").isEmpty)
        XCTAssertEqual(PTSLRenderName.toRename(clips: list, files: ["f9": dir + "Gtr-BeatKey_07.wav"], suffix: "120C").count, 1)
    }

    func testAFileAlreadyNamedIsLeftAlone() {
        let files = ["f1": dir + "bk-render-src.wav", "f2": dir + "bk-render-src-120C_01.wav"]
        XCTAssertTrue(PTSLRenderName.toRename(clips: PTSLRenderName.clips(proToolsAfterRender), files: files, suffix: "120C").isEmpty)
        XCTAssertTrue(PTSLRenderName.named(dir + "x-120C_01.L.wav", "x-120C_01"))
    }

    func testAnotherRendersEndingIsLeftAlone() {
        let files = ["f1": dir + "bk-render-src.wav", "f2": dir + "bk-render-src-BeatKey_01.wav"]
        XCTAssertTrue(PTSLRenderName.toRename(clips: PTSLRenderName.clips(proToolsAfterRender), files: files, suffix: "98F#m").isEmpty)
    }

    private func fake(renames: Bool, refuses: Bool = false, appearsOn: Int = 1) -> (PTSLRenderName.Call, () -> [String]) {
        var calls: [String] = []
        var lists = 0
        var renamed = false
        let call: PTSLRenderName.Call = { command, body in
            calls.append("\(command)")
            switch command {
            case .getClipList:
                lists += 1
                return lists >= appearsOn ? self.proToolsAfterRender : ["clip_list": [self.clip("bk-render-src.L", "bk-render-src", "f1", 0, 768000)]]
            case .getFileLocation:
                let name = renamed ? "bk-render-src-120C_01" : "bk-render-src-BeatKey_01"
                return ["file_locations": [["path": self.dir + "bk-render-src.wav", "file_id": "f1"], ["path": self.dir + name + ".wav", "file_id": "f2"]]]
            case .renameTargetClip:
                XCTAssertEqual(body["clip_name"] as? String, "bk-render-src-120C_01")
                XCTAssertEqual(body["new_name"] as? String, "bk-render-src-120C_01")
                XCTAssertEqual(body["rename_file"] as? Bool, true)
                renamed = renames
                if refuses { throw PTSLClient.Failure.failed(command: "renameTargetClip", error: "") }
                return [:]
            default:
                return [:]
            }
        }
        return (call, { calls })
    }

    func testTheFileIsRenamedToTheClipsNameAndCheckedOnDisk() {
        let (call, calls) = fake(renames: true)
        let line = PTSLRenderName.run(suffix: "120C", call: call, pause: { _ in })
        XCTAssertEqual(line, "render rename: \"bk-render-src-120C_01\" file now bk-render-src-120C_01.wav")
        XCTAssertEqual(calls(), ["getClipList", "getFileLocation", "renameTargetClip", "getFileLocation"])
    }

    func testTheClipIsWaitedForUntilProToolsListsIt() {
        let (call, calls) = fake(renames: true, appearsOn: 3)
        XCTAssertFalse(PTSLRenderName.run(suffix: "120C", call: call, pause: { _ in }).hasPrefix("ERROR"))
        XCTAssertEqual(calls().filter { $0 == "getClipList" }.count, 3)
    }

    func testARefusalThatStillRenamedIsNotAnError() {
        let (call, _) = fake(renames: true, refuses: true)
        let line = PTSLRenderName.run(suffix: "120C", call: call, pause: { _ in })
        XCTAssertTrue(line.hasPrefix("render rename: \"bk-render-src-120C_01\" file now bk-render-src-120C_01.wav (Pro Tools said:"), line)
    }

    func testAFileThatKeptItsNameIsAnError() {
        let (call, _) = fake(renames: false)
        XCTAssertTrue(PTSLRenderName.run(suffix: "120C", call: call, pause: { _ in }).hasPrefix("ERROR render rename: \"bk-render-src-120C_01\" file still bk-render-src-BeatKey_01.wav"))
    }

    func testAClipThatNeverShowsUpIsAnError() {
        let (call, calls) = fake(renames: true, appearsOn: 99)
        XCTAssertTrue(PTSLRenderName.run(suffix: "120C", call: call, tries: 4, pause: { _ in }).hasPrefix("ERROR render rename: no new -BeatKey_NN file"))
        XCTAssertFalse(calls().contains("renameTargetClip"))
    }

    func testTheListenerHandsTheEndingToTheRename() {
        var got: String?
        let done = expectation(description: "renamed")
        let l = PluginRenderListener(transport: .init(post: { _, _ in }, observe: { _, _ in }), rename: { got = $0; return "render rename: ok" })
        l.handle(PluginRender.userInfo(suffix: "98F#m")) { done.fulfill() }
        wait(for: [done], timeout: 2)
        XCTAssertEqual(got, "98F#m")
    }
}
