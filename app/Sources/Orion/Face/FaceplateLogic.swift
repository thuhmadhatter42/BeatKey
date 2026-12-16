import Foundation
import UniformTypeIdentifiers

enum Faceplate {
    static func isLit(_ text: String, busy: Bool) -> Bool {
        !busy && text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http")
    }

    static func isFindLit(_ picked: [URL], busy: Bool) -> Bool { !busy && !picked.isEmpty }

    static func pickLabel(_ picked: [URL]) -> String? {
        switch picked.count {
        case 0: return nil
        case 1: return picked[0].lastPathComponent
        default: return "\(picked.count) files"
        }
    }

    static func tempoPeriod(_ bpm: String?) -> TimeInterval? {
        guard let s = bpm, let v = Double(s), v.isFinite, v > 0 else { return nil }
        return 60 / v
    }

    static func stageText(_ stage: String) -> String {
        switch stage {
        case "downloading": return "DOWNLOADING"
        case "updating": return "UPDATING THE DOWNLOADER"
        case "allow-downloads": return "ALLOW DOWNLOADS ACCESS"
        case "analyzing": return "FINDING BPM AND KEY"
        case "renaming": return "RENAMING THE FILE"
        case "doctor-ytdlp": return "DOCTOR · YT-DLP"
        case "doctor-ffmpeg": return "DOCTOR · FFMPEG"
        case "doctor-js": return "DOCTOR · JS"
        case "doctor-analyzer": return "DOCTOR · ANALYZER"
        case "doctor-downloads": return "DOCTOR · DOWNLOADS"
        default: return stage.uppercased()
        }
    }

    static let loginCapLabel = "LOG IN"
    static let loginNextLine = "LOG IN ONCE TO DOWNLOAD IT"
    static let cantDownloadLine = "\(Brand.wordmark) CAN'T DOWNLOAD IT"

    static func loginLines(_ p: LoginPrompt, inApp: Bool = FaceLogin.inApp) -> (String, String) {
        let first: String
        switch p.reason {
        case "age": first = "THIS VIDEO IS AGE-RESTRICTED"
        case "members": first = "THIS VIDEO IS FOR MEMBERS"
        default: first = "THE SITE WANTS A LOGIN"
        }
        return (first, inApp ? loginNextLine : cantDownloadLine)
    }

    enum Step: Equatable { case done, on, off }

    static func steps(_ stage: String) -> [(String, Step)] {
        let order = ["DOWNLOAD", "ANALYZE", "RENAME"]
        let at: Int
        switch stage {
        case "analyzing": at = 1
        case "renaming": at = 2
        default: at = 0
        }
        return order.enumerated().map { i, n in (n, i < at ? .done : (i == at ? .on : .off)) }
    }

    static func doctorSteps(_ stage: String) -> [(String, Step)] {
        let names = ["YT-DLP", "FFMPEG", "JS", "ANALYZER", "DOWNLOADS"]
        let at = DoctorReport.stages.firstIndex(of: stage) ?? 0
        return names.enumerated().map { i, n in (n, i < at ? .done : (i == at ? .on : .off)) }
    }

    static func isDoctorStage(_ stage: String) -> Bool { stage.hasPrefix("doctor-") }

    static func stepLights(stage: String, download: Bool) -> [(String, Step)] {
        if isDoctorStage(stage) { return doctorSteps(stage) }
        return download ? steps(stage) : [("ANALYZE", .on)]
    }

    static let idleTitle = "Drop a beat"
    static let idleHint = "or paste a link, open a file or listen"
    static let idleLabel = "No reading yet. Paste a link, analyze a file or listen."

    static func isPermissionError(_ message: String) -> Bool {
        let m = message.lowercased()
        return m.contains("operation not permitted") || m.contains("eperm") || m.contains("[errno 1]")
    }

    static func failureHint(download: Bool) -> String { download ? Brand.downloadHint : Brand.doctorHint }

    static func partialNote(_ unread: Int) -> String {
        "\(unread) \(unread == 1 ? "FILE" : "FILES") COULDN'T BE READ · \(Brand.doctorHint)"
    }

    static func errorText(_ message: String) -> String {
        if isPermissionError(message) { return DoctorReport.permissionHint.uppercased() }
        var m = message.trimmingCharacters(in: .whitespacesAndNewlines)
        while m.hasSuffix(".") { m.removeLast() }
        return m.uppercased()
    }

    static let audioExtensions: Set<String> = ["mp3", "wav", "aif", "aiff", "flac", "m4a", "aac", "ogg", "caf",
                                               "mp4", "m4v", "mov", "mid", "midi"]

    static func audioFiles(_ urls: [URL]) -> [URL] {
        urls.filter { u in
            guard u.isFileURL else { return false }
            let regular: Bool
            do { regular = try u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true } catch {
                let e = error as NSError
                AppLog.log("drop: a dropped item's type could not be read (\(e.domain) \(e.code)); left out")
                return false
            }
            guard regular else { return false }
            let ext = u.pathExtension.lowercased()
            if audioExtensions.contains(ext) { return true }
            return UTType(filenameExtension: ext)?.conforms(to: .audio) ?? false
        }
    }

    static func expandFolders(_ urls: [URL]) -> [URL] {
        urls.flatMap { u -> [URL] in
            guard u.isFileURL,
                  let v = try? u.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
                  v.isDirectory == true, v.isPackage != true else { return [u] }
            let kids: [URL]
            do {
                kids = try FileManager.default.contentsOfDirectory(
                    at: u, includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
            } catch {
                let e = error as NSError
                AppLog.log("drop: a dropped folder could not be listed (\(e.domain) \(e.code)); nothing read from it")
                return []
            }
            return kids.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        }
    }

    static func fileLine(_ r: Result) -> String {
        let p = fileParts(r)
        return "\(p.name) · \(p.folder)"
    }

    static func fileParts(_ r: Result) -> (name: String, folder: String) {
        (r.name, r.file.deletingLastPathComponent().lastPathComponent)
    }
}

struct Pager: Equatable {
    private(set) var count: Int = 0
    private(set) var index: Int = 0

    mutating func reset(count: Int) {
        self.count = max(0, count)
        index = max(0, self.count - 1)
    }
    mutating func next() { if index + 1 < count { index += 1 } }
    mutating func previous() { if index > 0 { index -= 1 } }
    var caption: String? { count > 1 ? "\(index + 1) OF \(count)" : nil }
}

enum LastAction { case download, analyze }

