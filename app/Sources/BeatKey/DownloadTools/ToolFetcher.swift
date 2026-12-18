import CryptoKit
import Foundation

enum ToolRelease {
    static let ytdlpLatest = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest")!
    static let ytdlpAsset = "yt-dlp_macos"
    static let ytdlpSums = "SHA2-256SUMS"
    static let denoVersion = "2.9.8"
    static let denoSHA256 = [
        "arm64": "9f0bf660393da2eaff044cdc7444cb08c73f235849b61d224d825a194ce7c98e",
        "x86_64": "4b2f5edd2639b7470f034238b321d7002d8dfb4726d8558f52c17afac370eb2c",
    ]

    static func ytdlpFile(tag: String, _ name: String) -> URL {
        URL(string: "https://github.com/yt-dlp/yt-dlp/releases/download/\(tag)/\(name)")!
    }

    static func denoAsset(arch: String) -> String {
        "deno-\(arch == "arm64" ? "aarch64" : "x86_64")-apple-darwin.zip"
    }

    static func deno(arch: String) -> URL {
        URL(string: "https://github.com/denoland/deno/releases/download/v\(denoVersion)/\(denoAsset(arch: arch))")!
    }

    static func ytdlpTag(fromLatest location: URL) throws -> String {
        let tag = location.lastPathComponent
        guard location.host == "github.com", location.path.hasPrefix("/yt-dlp/yt-dlp/releases/tag/"),
              tag.range(of: #"^\d{4}\.\d{2}\.\d{2}(\.\d+)?$"#, options: .regularExpression) != nil else {
            throw ToolFetchError.badRelease("the latest yt-dlp release points at \(location.absoluteString)")
        }
        return tag
    }

    static func checksum(of asset: String, in sums: String) throws -> String {
        for line in sums.split(whereSeparator: \.isNewline) {
            let f = line.split(separator: " ", omittingEmptySubsequences: true)
            guard f.count == 2, f[1] == asset else { continue }
            let hex = f[0].lowercased()
            guard hex.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else { break }
            return hex
        }
        throw ToolFetchError.badRelease("\(ytdlpSums) lists no SHA-256 for \(asset)")
    }
}

enum ToolFetchError: Error, Equatable, CustomStringConvertible {
    case network(String)
    case badRelease(String)
    case checksumMismatch(asset: String, expected: String, got: String)
    case install(String)
    case wontRun(String)

    var description: String {
        switch self {
        case .network(let why): return "network: \(why)"
        case .badRelease(let why): return "release: \(why)"
        case .checksumMismatch(let a, let e, let g): return "checksum mismatch for \(a): published \(e), downloaded \(g); thrown away"
        case .install(let why): return "install: \(why)"
        case .wontRun(let why): return "launch: \(why)"
        }
    }

    func userMessage(_ tool: DownloadTool) -> String {
        let n = tool.displayName
        switch self {
        case .network: return "Couldn't get \(n) from GitHub. Check your connection and try again."
        case .badRelease: return "Couldn't find \(n) on its GitHub release page. Try again later."
        case .checksumMismatch: return "The \(n) download didn't match its published checksum, so Beat Key threw it away. Try again later."
        case .install: return "Beat Key couldn't save \(n) in its Application Support folder."
        case .wontRun: return "\(n) was downloaded but won't run on this Mac."
        }
    }
}

struct ToolFetchFailure: Error, CustomStringConvertible {
    let tool: DownloadTool
    let error: ToolFetchError
    var description: String { "\(tool.displayName) \(error)" }
    var userMessage: String { error.userMessage(tool) }
}

protocol ToolHTTP {
    func location(of url: URL) throws -> URL
    func get(_ url: URL, progress: @escaping (Double) -> Void) throws -> Data
}

struct ToolFetcher {
    let runtime: Runtime
    var http: ToolHTTP = URLSessionHTTP()
    var runner: CommandRunner = RealRunner()

    static func stage(_ tool: DownloadTool, percent: Int?) -> String {
        "getting \(tool.displayName)" + (percent.map { " · \($0)%" } ?? "")
    }

    static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    func install(_ tools: [DownloadTool], progress: @escaping (String) -> Void) throws {
        for t in tools {
            do { try install(t, progress: progress) } catch let e as ToolFetchError {
                AppLog.log("download tools: \(t.displayName) FAILED: \(e)")
                throw ToolFetchFailure(tool: t, error: e)
            }
        }
    }

    private func install(_ tool: DownloadTool, progress: @escaping (String) -> Void) throws {
        progress(ToolFetcher.stage(tool, percent: nil))
        let (url, asset, expected) = try source(tool)
        var shown = -1
        let data = try http.get(url) { f in
            let p = min(max(Int(f * 100), 0), 100)
            if p != shown { shown = p; progress(ToolFetcher.stage(tool, percent: p)) }
        }
        let got = ToolFetcher.sha256(data)
        guard got == expected else { throw ToolFetchError.checksumMismatch(asset: asset, expected: expected, got: got) }
        let fm = FileManager.default
        let work = runtime.supportBin.appendingPathComponent(".fetch-\(tool.fileName)-\(getpid())")
        defer { try? fm.removeItem(at: work) }
        let exe: URL
        do {
            try fm.createDirectory(at: runtime.supportBin, withIntermediateDirectories: true)
            if fm.fileExists(atPath: work.path) { try fm.removeItem(at: work) }
            try fm.createDirectory(at: work, withIntermediateDirectories: true)
            exe = try unpack(tool, data, asset: asset, into: work)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
        } catch let e as ToolFetchError { throw e } catch {
            throw ToolFetchError.install("\(work.path): \(error)")
        }
        let r = runner.run(exe, ["--version"], environment: nil, timeout: Runtime.versionTimeout)
        guard r.status == 0 else {
            throw ToolFetchError.wontRun("\(exe.lastPathComponent) --version exited \(r.status): \(r.output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300))")
        }
        let dest = runtime.path(tool)
        guard rename(exe.path, dest.path) == 0 else {
            throw ToolFetchError.install("could not move it to \(dest.path): \(String(cString: strerror(errno)))")
        }
        let version = r.output.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        AppLog.log("download tools: \(tool.displayName) \(version) installed at \(dest.path) from \(url.absoluteString) (sha256 \(got) matches)")
    }

    private func source(_ tool: DownloadTool) throws -> (URL, String, String) {
        switch tool {
        case .ytdlp:
            let tag = try ToolRelease.ytdlpTag(fromLatest: try http.location(of: ToolRelease.ytdlpLatest))
            let sums = try http.get(ToolRelease.ytdlpFile(tag: tag, ToolRelease.ytdlpSums)) { _ in }
            let sha = try ToolRelease.checksum(of: ToolRelease.ytdlpAsset, in: String(decoding: sums, as: UTF8.self))
            return (ToolRelease.ytdlpFile(tag: tag, ToolRelease.ytdlpAsset), ToolRelease.ytdlpAsset, sha)
        case .deno:
            guard let sha = ToolRelease.denoSHA256[runtime.arch] else {
                throw ToolFetchError.badRelease("no Deno build for \(runtime.arch)")
            }
            return (ToolRelease.deno(arch: runtime.arch), ToolRelease.denoAsset(arch: runtime.arch), sha)
        }
    }

    private func unpack(_ tool: DownloadTool, _ data: Data, asset: String, into work: URL) throws -> URL {
        let file = work.appendingPathComponent(asset)
        try data.write(to: file)
        guard tool == .deno else { return file }
        let out = work.appendingPathComponent("unzipped")
        let r = runner.run(URL(fileURLWithPath: "/usr/bin/ditto"), ["-x", "-k", file.path, out.path],
                           environment: nil, timeout: 120)
        let exe = out.appendingPathComponent(tool.fileName)
        guard r.status == 0, FileManager.default.fileExists(atPath: exe.path) else {
            throw ToolFetchError.install("unzipping \(asset) exited \(r.status): \(r.output.trimmingCharacters(in: .whitespacesAndNewlines).suffix(300))")
        }
        return exe
    }
}

struct URLSessionHTTP: ToolHTTP {
    static let maxBytes = 300_000_000

    func location(of url: URL) throws -> URL {
        let c = HTTPCall(follow: false, progress: { _ in })
        _ = try c.run(url)
        guard let to = c.redirect else { throw ToolFetchError.badRelease("\(url.absoluteString) did not redirect to a release") }
        return to
    }

    func get(_ url: URL, progress: @escaping (Double) -> Void) throws -> Data {
        try HTTPCall(follow: true, progress: progress).run(url)
    }
}

private final class HTTPCall: NSObject, URLSessionDataDelegate {
    let follow: Bool
    let progress: (Double) -> Void
    private(set) var redirect: URL?
    private var data = Data()
    private var expected: Int64 = -1
    private var status = 0
    private var failure: ToolFetchError?
    private let done = DispatchSemaphore(value: 0)

    init(follow: Bool, progress: @escaping (Double) -> Void) {
        self.follow = follow
        self.progress = progress
    }

    func run(_ url: URL) throws -> Data {
        guard url.scheme == "https" else { throw ToolFetchError.network("refused a URL that is not https: \(url.absoluteString)") }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 900
        let session = URLSession(configuration: cfg, delegate: self, delegateQueue: nil)
        session.dataTask(with: url).resume()
        done.wait()
        session.finishTasksAndInvalidate()
        if let f = failure { throw f }
        if follow, !(200..<300).contains(status) {
            throw ToolFetchError.network("HTTP \(status) for \(url.absoluteString)")
        }
        return data
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard follow else { redirect = request.url; completionHandler(nil); return }
        guard request.url?.scheme == "https" else {
            failure = .network("redirected to a URL that is not https: \(request.url?.absoluteString ?? "?")")
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        expected = response.expectedContentLength
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
        data.append(chunk)
        if data.count > URLSessionHTTP.maxBytes {
            failure = .network("\(dataTask.originalRequest?.url?.absoluteString ?? "?") is larger than \(URLSessionHTTP.maxBytes) bytes")
            dataTask.cancel()
            return
        }
        if expected > 0 { progress(Double(data.count) / Double(expected)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let e = error, failure == nil { failure = .network("\(task.originalRequest?.url?.absoluteString ?? "?"): \(e.localizedDescription)") }
        done.signal()
    }
}
