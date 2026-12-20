import AppKit
import SwiftUI
import XCTest
@testable import BeatKey

final class SendNoticeRenderTests: XCTestCase {
    @MainActor
    func testRenderSendNoticesOnTheLCD() throws {
        guard #available(macOS 13.0, *) else { throw XCTSkip("ImageRenderer is macOS 13+") }
        Pocket.snapshot = true
        defer { Pocket.snapshot = false }
        let out = try SnapshotOutput.folder(for: self)
        func write(_ s: PocketState, _ name: String) throws {
            let v = FaceplateFace(state: s, picked: [], url: .constant(s.url), fieldFocused: .constant(false), pickFocused: .constant(false))
            let r = ImageRenderer(content: v.environment(\.colorScheme, .dark))
            r.scale = 2
            let cg = try XCTUnwrap(r.cgImage, "no image for \(name)")
            let png = try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
            try png.write(to: out.appendingPathComponent("\(name).png"))
        }
        var base = PocketState()
        base.source = "System Audio"
        base.daw = "Pro Tools"
        let r = Result(file: URL(fileURLWithPath: "/x/Beats/cm-100bpm.wav"), name: "cm-100bpm.wav", bpm: "100.00",
                       keys: [("Eb", 40), ("Cm", 26), ("Ab", 13)], bpmExact: 100, tuningCents: -1)
        let file = Readout.result(r, page: nil, download: true, options: ResultOptions(factor: .one, tuning: Tuning.meter(-1, reference: 440), onCycleTempo: {}))

        var ok = base
        ok.readout = Faceplate.noticed(file, SendNotice.Line(text: "SENT TO PRO TOOLS ✓", failed: false))
        try write(ok, "send-notice-sent")

        var failed = base
        failed.readout = Faceplate.noticed(file, SendNotice.Line(text: "PRO TOOLS: KEY NOT SET", failed: true))
        try write(failed, "send-notice-key-not-set")

        var empty = base
        empty.readout = Faceplate.noticed(.idle, SendNotice.Line(text: SendNotice.noReading, failed: true))
        try write(empty, "send-notice-no-reading")

        var listening = base
        listening.listening = true
        listening.readout = Faceplate.noticed(.listening(status: "LISTENING"), SendNotice.Line(text: SendNotice.noReading, failed: true))
        try write(listening, "send-notice-no-reading-listening")
    }
}
