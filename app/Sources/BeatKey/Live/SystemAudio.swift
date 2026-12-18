import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import ScreenCaptureKit

@available(macOS 13.0, *)
final class SystemAudioCapture: NSObject, AudioCapture, SCStreamOutput, SCStreamDelegate {
    let appBundleID: String?
    var onDrop: ((CaptureDrop) -> Void)?
    private var dropped = false
    private var quitWatch: AppQuitWatch?
    private var stream: SCStream?
    private let queue = DispatchQueue(label: "com.jshriver.beatkey.system-audio")
    private var onSamples: (([Float]) -> Void)?
    private var onError: ((String) -> Void)?
    private var stopped = false
    private lazy var feed = MonoFeed(label: scopeLabel)
    private var retries = 0
    private var retryWork: DispatchWorkItem?
    private var wakeObserver: NSObjectProtocol?

    init(appBundleID: String? = nil) {
        self.appBundleID = appBundleID
        super.init()
    }

    /// What the content filter does: every app, only the chosen app, or the chosen app is not open.
    enum FilterChoice: Equatable {
        case everyApp
        case only(String)
        case appGone(String)
    }

    /// Pure: `app` = the chosen app's bundle id (nil = every app), `shareable` = the bundle ids
    /// ScreenCaptureKit can filter on right now.
    static func filterChoice(app: String?, shareable: [String]) -> FilterChoice {
        guard let id = app else { return .everyApp }
        return shareable.contains(id) ? .only(id) : .appGone(id)
    }

    private var scopeLabel: String { appBundleID.map { "app \($0)" } ?? "all apps" }

    /// Once, on the capture's queue: the chosen app is gone.
    private func reportGone(_ why: String) {
        queue.async { [weak self] in
            guard let self = self, !self.stopped, !self.dropped else { return }
            self.dropped = true
            AppLog.log("system audio: \(self.scopeLabel) is gone (\(why)); telling Listen")
            self.onDrop?(.gone(why: why))
        }
    }

    static let permissionText = MacAudio.screen.permissionText

    func start(onSamples: @escaping ([Float]) -> Void, onError: @escaping (String) -> Void) {
        self.onSamples = onSamples
        self.onError = onError
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.queue.async { self?.reopen(now: true, why: "screen woke") }
        }
        quitWatch = appBundleID.map { id in AppQuitWatch(id) { [weak self] in self?.reportGone("app quit") } }
        begin()
    }

    private func begin() {
        guard !stopped, let onError = onError else { return }
        guard SystemPermissions.isGranted(.screen) else {
            AppLog.log("system audio: screen & system audio recording not allowed; opening the permission guide")
            PermissionGuide.shared.need(.screen, why: "Listen on Mac audio")
            onError(SystemAudioCapture.permissionText); return
        }
        SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: false) { [weak self] content, error in
            guard let self = self, !self.stopped else { return }
            guard let display = content?.displays.first else {
                AppLog.log("system audio: no display yet for \(self.scopeLabel) (\(error.map { "\($0)" } ?? "none")), retrying")
                self.queue.async { self.reopen(now: false, why: "no display") }
                return
            }
            // Every app unless Add App chose one (J, 2026-11-10; Add App 2026-11-18). Mic isolation
            // is the Input choice in Settings.
            let apps = content?.applications ?? []
            let filter: SCContentFilter
            switch SystemAudioCapture.filterChoice(app: self.appBundleID, shareable: apps.compactMap(\.bundleIdentifier)) {
            case .everyApp:
                filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
            case .only(let id):
                guard let app = apps.first(where: { $0.bundleIdentifier == id }) else { self.reportGone("not shareable"); return }
                AppLog.log("system audio: capturing only app \(id)")
                filter = SCContentFilter(display: display, including: [app], exceptingWindows: [])
            case .appGone(let id):
                AppLog.log("system audio: app \(id) is not among the \(apps.count) apps ScreenCaptureKit can filter")
                self.reportGone("not open")
                return
            }
            let cfg = SCStreamConfiguration()
            cfg.capturesAudio = true
            cfg.excludesCurrentProcessAudio = true
            cfg.sampleRate = SystemAudioCapture.captureRate
            cfg.channelCount = 2
            cfg.width = 2
            cfg.height = 2
            cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            cfg.showsCursor = false
            let s = SCStream(filter: filter, configuration: cfg, delegate: self)
            do {
                try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: self.queue)
                // a screen output too, or SCK logs a dropped frame every second
                try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: self.queue)
            } catch {
                AppLog.log("system audio: could not add the stream output for \(self.scopeLabel): \(error)")
                onError(SystemAudioCapture.text(error)); return
            }
            s.startCapture { [weak self] err in
                guard let err = err else { return }
                if SystemAudioCapture.isPermission(err) {
                    AppLog.log("system audio: start refused for \(self?.scopeLabel ?? "?"): \(err)")
                    PermissionGuide.shared.need(.screen, why: "Listen on Mac audio (start refused)")
                    onError(SystemAudioCapture.text(err)); return
                }
                AppLog.log("system audio: start failed for \(self?.scopeLabel ?? "?") (\(err)), retrying")
                self?.queue.async { self?.reopen(now: false, why: "start failed") }
            }
            self.stream = s
        }
    }

    func stop() {
        stopped = true
        retryWork?.cancel()
        if let w = wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(w); wakeObserver = nil }
        quitWatch = nil
        stream?.stopCapture { _ in }
        stream = nil
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .audio, sb.isValid, let emit = onSamples else { return }
        if retries > 0 { AppLog.log("system audio: back after \(retries) retr\(retries == 1 ? "y" : "ies")"); retries = 0 }
        guard let fd = CMSampleBufferGetFormatDescription(sb),
              let rate = CMAudioFormatDescriptionGetStreamBasicDescription(fd)?.pointee.mSampleRate, rate > 0
        else { return }
        do { emit(try sb.withAudioBufferList { list, _ in feed.process(list, rate: rate) }) }
        catch { feed.note("audio buffer list unreadable: \(error)") }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        guard !stopped else { return }
        AppLog.log("system audio stopped: \(error)")
        if SystemAudioCapture.isPermission(error) {
            PermissionGuide.shared.need(.screen, why: "Listen on Mac audio (stream stopped)")
            onError?(SystemAudioCapture.text(error)); return
        }
        queue.async { self.reopen(now: false, why: "stream stopped") }
    }

    /// Runs on `queue`. Drops the dead stream and opens a new one, now or after a backoff.
    private func reopen(now: Bool, why: String) {
        guard !stopped else { return }
        retryWork?.cancel()
        stream?.stopCapture { _ in }
        stream = nil
        let delays: [Double] = [2, 5, 10]
        let wait = now ? 0.5 : (retries < delays.count ? delays[retries] : 30)
        retries += 1
        AppLog.log("system audio: reopening in \(wait) s (\(why), try \(retries))")
        let w = DispatchWorkItem { [weak self] in self?.begin() }
        retryWork = w
        queue.asyncAfter(deadline: .now() + wait, execute: w)
    }

    static func isPermission(_ error: Error) -> Bool {
        let e = error as NSError
        return e.domain == SCStreamErrorDomain && e.code == SCStreamError.userDeclined.rawValue
    }

    /// A rate SCK actually supports (8000, 16000, 24000, 48000).
    static let captureRate = 48000

    static func text(_ error: Error) -> String {
        let e = error as NSError
        if e.domain == SCStreamErrorDomain && e.code == SCStreamError.userDeclined.rawValue { return permissionText }
        return "SYSTEM AUDIO STOPPED: \(e.localizedDescription.uppercased())"
    }
}
