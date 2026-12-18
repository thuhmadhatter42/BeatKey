import Foundation

struct AudioTags: Equatable {
    var title: String?
    var artist: String?
    var bpm: String?
    var key: String?
}

struct AudioSource: Equatable {
    let codec: String
    let sampleRate: Int
    let channels: Int
}

enum AudioArgs {
    static let aacBitrate = "256k"

    static func codecArgs(_ format: DownloadFormat, source: AudioSource) -> [String] {
        switch format {
        case .mp3: return ["-c:a", "libmp3lame", "-q:a", "0"]
        case .wav: return ["-c:a", "pcm_s24le"]
        case .aiff: return ["-c:a", "pcm_s24be", "-write_id3v2", "1"]
        case .m4a:
            let audio = source.codec == "aac" ? ["-c:a", "copy"] : ["-c:a", "aac", "-b:a", aacBitrate]
            return audio + ["-movflags", "+faststart"]
        }
    }

    static func metadata(_ format: DownloadFormat, _ tags: AudioTags) -> [String] {
        var out: [String] = []
        func add(_ k: String, _ v: String?) {
            if let v = v?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty { out += ["-metadata", "\(k)=\(v)"] }
        }
        add("title", tags.title)
        add("artist", tags.artist)
        let bpm = tags.bpm.flatMap { Double($0) }.map { String(Int($0.rounded())) }
        if format.hasBpmKeyFrames {
            add("TBPM", bpm)
            add("TKEY", tags.key)
        } else {
            let line = [bpm.map { "\($0) BPM" }, tags.key].compactMap { $0 }.joined(separator: " ")
            add("comment", line)
        }
        return out
    }

    static func convert(input: URL, source: AudioSource, format: DownloadFormat, tags: AudioTags,
                        cover: URL?, output: URL) -> [String] {
        var a = ["-nostdin", "-v", "error", "-y", "-i", input.path]
        let withCover = cover != nil && format.carriesCover
        if withCover, let c = cover { a += ["-i", c.path] }
        a += ["-map", "0:a:0"]
        if withCover { a += ["-map", "1:v:0", "-c:v", "copy", "-disposition:v", "attached_pic"] }
        return a + codecArgs(format, source: source) + metadata(format, tags) + [output.path]
    }

    static func retag(input: URL, format: DownloadFormat, tags: AudioTags, output: URL) -> [String] {
        var a = ["-nostdin", "-v", "error", "-y", "-i", input.path, "-map", "0", "-c", "copy"]
        if format == .m4a { a += ["-movflags", "+faststart"] }
        if format == .aiff { a += ["-write_id3v2", "1"] }
        return a + metadata(format, tags) + [output.path]
    }

    static func probe(_ file: URL) -> [String] {
        ["-v", "error", "-select_streams", "a:0", "-show_entries", "stream=codec_name,sample_rate,channels",
         "-of", "json", file.path]
    }

    static func parseProbe(_ json: String) -> AudioSource? {
        guard let obj = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let s = (obj["streams"] as? [[String: Any]])?.first,
              let codec = s["codec_name"] as? String,
              let rate = Int("\(s["sample_rate"] ?? "")"),
              let ch = (s["channels"] as? NSNumber)?.intValue else { return nil }
        return AudioSource(codec: codec, sampleRate: rate, channels: ch)
    }
}

protocol AudioConverting {
    func convert(_ input: URL, to output: URL, format: DownloadFormat, tags: AudioTags, cover: URL?) -> String?
    func retag(_ file: URL, format: DownloadFormat, tags: AudioTags) -> Bool
}

struct AudioConverter: AudioConverting {
    let ffmpeg: URL
    let ffprobe: URL
    let environment: [String: String]
    var runner: ToolRunner = SpawnRunner()
    var timeout: TimeInterval = 600

    static func lastLine(_ r: ToolRun) -> String {
        r.err.split(whereSeparator: \.isNewline).last.map { Downloader.redact(String($0)) } ?? "(no output)"
    }

    static func failure(_ step: String, _ reason: String, _ r: ToolRun) {
        let code = r.code.map(String.init) ?? "timeout"
        AppLog.log("ERROR \(step): \(reason) (exit \(code)): \(lastLine(r))")
    }

    static func convertMessage(_ format: DownloadFormat) -> String {
        "Beat Key couldn't convert the download to \(format.spoken). Try MP3, or run Beat Key › Run Doctor."
    }

    static let probeMessage = "Beat Key couldn't read the audio the site sent. Try again, or run Beat Key › Run Doctor."

    func probe(_ file: URL) -> AudioSource? {
        let r = runner.run(ffprobe, AudioArgs.probe(file), environment: environment, timeout: 60)
        guard r.code == 0, let s = AudioArgs.parseProbe(r.out) else {
            AudioConverter.failure("probe", "no audio stream read from \(file.lastPathComponent)", r)
            return nil
        }
        return s
    }

    private func staging(_ file: URL, _ tag: String) -> URL {
        file.deletingLastPathComponent().appendingPathComponent(".\(file.deletingPathExtension().lastPathComponent).\(tag).\(file.pathExtension)")
    }

    private func place(_ temp: URL, at final: URL, step: String) -> Bool {
        do {
            if FileManager.default.fileExists(atPath: final.path) {
                _ = try FileManager.default.replaceItemAt(final, withItemAt: temp)
            } else {
                try FileManager.default.moveItem(at: temp, to: final)
            }
            return true
        } catch {
            AppLog.log("ERROR \(step): could not put \(final.lastPathComponent) in place: \(error)")
            try? FileManager.default.removeItem(at: temp)
            return false
        }
    }

    func convert(_ input: URL, to output: URL, format: DownloadFormat, tags: AudioTags, cover: URL?) -> String? {
        guard let source = probe(input) else { return AudioConverter.probeMessage }
        let temp = staging(output, "converting")
        let r = runner.run(ffmpeg, AudioArgs.convert(input: input, source: source, format: format, tags: tags, cover: cover, output: temp),
                           environment: environment, timeout: timeout)
        guard r.code == 0, FileManager.default.fileExists(atPath: temp.path) else {
            AudioConverter.failure("convert", "\(source.codec) \(source.sampleRate) Hz to \(format.ext) failed", r)
            try? FileManager.default.removeItem(at: temp)
            return AudioConverter.convertMessage(format)
        }
        guard place(temp, at: output, step: "convert") else { return AudioConverter.convertMessage(format) }
        return nil
    }

    func retag(_ file: URL, format: DownloadFormat, tags: AudioTags) -> Bool {
        let temp = staging(file, "tagging")
        let r = runner.run(ffmpeg, AudioArgs.retag(input: file, format: format, tags: tags, output: temp),
                           environment: environment, timeout: timeout)
        guard r.code == 0, FileManager.default.fileExists(atPath: temp.path) else {
            AudioConverter.failure("tag", "could not write BPM and key into \(file.lastPathComponent)", r)
            try? FileManager.default.removeItem(at: temp)
            return false
        }
        return place(temp, at: file, step: "tag")
    }
}
