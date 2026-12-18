import Foundation

/// Pro Tools over PTSL (gRPC, 127.0.0.1:31416).
/// Send: PTSL 2026.4 has no command that sets the tempo or key rulers (every CommandId in the
/// SDK's PTSL.proto was checked), so tempo and key go in through Accessibility (the Tempo Change
/// and Key Change dialogs), and the tempo is read back over PTSL. No MIDI-file fallback.
/// Analyze Selection: CId_ExportClipsAsFiles writes the selected clip(s) to a temp folder as WAV,
/// and those files are analysed like any other.
struct ProToolsDriver: DAWDriver {
    let daw = DAW.proTools
    var port: UInt16 = PTSLClient.port

    func send(_ p: SendPayload) throws -> String {
        // Accessibility (Tempo Change / Key Change dialogs, AXRoutes.swift), tempo read back over PTSL.
        try AXDAWDriver.sendAX(.proTools, p, readBack: { try? sessionTempo() })
    }

    func selectionAudio() throws -> [URL] {
        let c = try connect()
        let dir = ProToolsDriver.exportFolder()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        do {
            try c.call(.exportClipsAsFiles, ProToolsDriver.exportBody(dir))
        } catch let PTSLClient.Failure.failed(_, e) {
            throw DAWError("Select a clip in the Pro Tools Edit window first (\(PTSLClient.errorText(e))).")
        }
        let files = ProToolsDriver.audioFiles(in: dir)
        guard !files.isEmpty else { throw DAWError("Pro Tools exported nothing. Select an audio clip (not MIDI) and try again.") }
        return files
    }

    private static let exportPrefix = "BeatKey-PT-"

    static func exportFolder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(exportPrefix + UUID().uuidString, isDirectory: true)
    }

    static func discard(_ files: [URL]) {
        for dir in Set(files.map { $0.deletingLastPathComponent() }) where dir.lastPathComponent.hasPrefix(exportPrefix) {
            do { try FileManager.default.removeItem(at: dir) } catch { AppLog.log("ERROR analyze selection: \(dir.path) could not be removed: \(error)") }
        }
    }

    static func exportBody(_ dir: URL) -> [String: Any] {
        ["file_path": dir.path.hasSuffix("/") ? dir.path : dir.path + "/",
         "format": "EFormat_Interleaved", "file_type": "EFType_WAV", "bit_depth": "BDepth_24",
         "duplicate_names": "RDNBy_AutoRenaming", "enforce_avid_compatibility": false]
    }

    static func audioFiles(in dir: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return items.filter { ["wav", "aif", "aiff"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// The tempo at the session start: the length of beat 1 in samples (GetTimeAsType) against
    /// the sample rate. Assumes a quarter-note beat, as the MIDI tempo does.
    func sessionTempo() throws -> Double {
        let c = try connect()
        func samples(_ bb: String) throws -> Double {
            let r = try c.call(.getTimeAsType, ["location": ["location": bb, "time_type": "TLType_BarsBeats"], "time_type": "TLType_Samples"])
            guard let loc = (r["converted_location"] as? [String: Any])?["location"] as? String, let v = Double(loc) else {
                throw DAWError("Pro Tools gave no time for \(bb).")
            }
            return v
        }
        let beat = try samples("1|2|000") - samples("1|1|000")
        let sr = try sampleRate(c)
        guard beat > 0 else { throw DAWError("Pro Tools gave a zero-length beat.") }
        return ProToolsDriver.bpm(beatSamples: beat, sampleRate: sr)
    }

    static func bpm(beatSamples: Double, sampleRate: Double) -> Double { 60 * sampleRate / beatSamples }

    private func sampleRate(_ c: PTSLClient) throws -> Double {
        let r = try c.call(.getSessionSampleRate)
        guard let s = r["sample_rate"] as? String, let v = ProToolsDriver.parseRate(s) else { throw DAWError("Pro Tools gave no sample rate.") }
        return v
    }

    /// "SR_48000" -> 48000.
    static func parseRate(_ s: String) -> Double? { Double(s.replacingOccurrences(of: "SR_", with: "")) }

    func editTool() throws -> EditTool { EditTool(try connect()) }

    func editInsertion() throws -> String {
        try connect().call(.getEditSelection, ["location_type": "TLType_BarsBeats"])["in_time"] as? String ?? "unknown"
    }

    struct EditTool {
        let call: (PTSLClient.Command, [String: Any]) throws -> [String: Any]

        init(_ client: PTSLClient) { call = { try client.call($0, $1) } }
        init(call: @escaping (PTSLClient.Command, [String: Any]) throws -> [String: Any]) { self.call = call }

        func selector() throws -> ToolSwitch {
            let now = try call(.getEditTool, [:])
            guard let held = now["current_setting"] as? String else { throw DAWError("Pro Tools did not say which Edit tool is on.") }
            let selector = (now["possible_settings"] as? [String])?.first { $0.hasSuffix("_Selector") } ?? "ETool_Selector"
            let set = { (tool: String) in _ = try call(.setEditTool, ["edit_tool": tool]) }
            return ToolSwitch(held: held, selector: selector, from: "PTSL", set: set)
        }
    }

    private func connect() throws -> PTSLClient {
        let c = try PTSLClient(port: port)
        try c.register()
        return c
    }
}
