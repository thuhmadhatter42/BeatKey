import AppKit

final class SendNotice: ObservableObject {
    static let shared = SendNotice()

    struct Line: Equatable {
        let text: String
        let failed: Bool
    }

    static let seconds: TimeInterval = 8
    static let noReading = "NO READING YET · NOTHING SENT"
    static let noDAW = "NO DAW OPEN · NOTHING SENT"
    static let busy = "STILL SENDING · TRY AGAIN"
    static let idleHint = "LISTEN TO A SONG OR ANALYZE A FILE, THEN SEND"

    @Published private(set) var line: Line?
    private var serial = 0

    func show(_ text: String, failed: Bool) {
        serial += 1
        let mine = serial
        line = Line(text: text, failed: failed)
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                             userInfo: [.announcement: text.capitalized, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        DispatchQueue.main.asyncAfter(deadline: .now() + SendNotice.seconds) { [weak self] in
            guard let self, self.serial == mine else { return }
            self.line = nil
        }
    }

    static func sent(_ outcomes: [SendOutcome]) -> Line {
        if outcomes.count == 1, let o = outcomes.first {
            return o.ok ? Line(text: "SENT TO \(o.daw.name.uppercased()) ✓", failed: false)
                        : Line(text: o.lcd ?? "\(o.daw.name.uppercased()) DID NOT TAKE IT", failed: true)
        }
        let took = outcomes.filter(\.ok).count
        return Line(text: "SENT TO \(took) OF \(outcomes.count) DAWS" + (took == outcomes.count ? " ✓" : ""), failed: took < outcomes.count)
    }
}

extension Faceplate {
    static func noticed(_ readout: Readout, _ notice: SendNotice.Line?) -> Readout {
        guard let n = notice else { return readout }
        switch readout {
        case .result(let r, let page, let download, _, var options):
            options.noteFailed = n.failed
            return .result(r, page: page, download: download, note: n.text, options: options)
        case .listening:
            return .listening(status: n.text)
        case .idle:
            return .error(n.text, download: false, hint: SendNotice.idleHint)
        case .working, .error, .doctor, .login:
            return readout
        }
    }
}
