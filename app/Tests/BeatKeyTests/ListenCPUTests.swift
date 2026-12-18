import AppKit
import Darwin
import SwiftUI
import XCTest
@testable import BeatKey

@MainActor
final class ListenCPUTests: XCTestCase {
    final class CountingHost<V: View>: NSHostingView<V> {
        var layouts = 0
        override func layout() {
            super.layout()
            layouts += 1
        }
    }

    struct Load: CustomStringConvertible {
        let layoutsPerSecond: Double
        let mainCPUPercent: Double
        let wakeupsPerSecond: Double
        var description: String {
            String(format: "%.1f layouts/s, main thread %.1f%% of a core, %.1f timer wakeups/s (whole test process)",
                   layoutsPerSecond, mainCPUPercent, wakeupsPerSecond)
        }
    }

    static func wakeups() -> UInt64 {
        var info = task_power_info()
        var count = mach_msg_type_number_t(MemoryLayout<task_power_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_POWER_INFO), $0, &count) }
        }
        XCTAssertEqual(kr, KERN_SUCCESS, "task_info(TASK_POWER_INFO) failed")
        return info.task_interrupt_wakeups
    }

    static func find<T: NSView>(_ type: T.Type, in v: NSView) -> T? {
        if let t = v as? T { return t }
        for s in v.subviews { if let t = find(type, in: s) { return t } }
        return nil
    }

    static func mainThreadSeconds() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<integer_t>.size)
        let port = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return .nan }
        let u = Double(info.user_time.seconds) + Double(info.user_time.microseconds) / 1e6
        let s = Double(info.system_time.seconds) + Double(info.system_time.microseconds) / 1e6
        return u + s
    }

    static func measure<V: View>(_ view: V, seconds: Double = 3, shown: ((NSView) -> Void)? = nil, during tick: (() -> Void)? = nil) -> Load {
        let tick = tick
        let host = CountingHost(rootView: view)
        host.frame = NSRect(origin: .zero, size: host.fittingSize)
        let screen = NSScreen.main?.frame ?? NSRect(x: 0, y: 0, width: 800, height: 600)
        let win = NSWindow(contentRect: NSRect(origin: CGPoint(x: screen.minX, y: screen.minY), size: host.frame.size),
                           styleMask: [.borderless], backing: .buffered, defer: false)
        win.isReleasedWhenClosed = false
        win.alphaValue = 0
        win.ignoresMouseEvents = true
        win.level = .init(rawValue: Int(CGWindowLevelForKey(.desktopWindow)))
        win.contentView = host
        win.orderFrontRegardless()
        defer { win.orderOut(nil); win.contentView = nil }
        let clock = tick.map { t in Timer(timeInterval: 0.05, repeats: true) { _ in t() } }
        clock.map { RunLoop.main.add($0, forMode: .common) }
        defer { clock?.invalidate() }
        func run(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        run(1)
        shown?(host)
        host.layouts = 0
        let c0 = mainThreadSeconds(), w0 = wakeups(), t0 = Date()
        run(seconds)
        let wall = Date().timeIntervalSince(t0)
        return Load(layoutsPerSecond: Double(host.layouts) / wall, mainCPUPercent: (mainThreadSeconds() - c0) / wall * 100,
                    wakeupsPerSecond: Double(wakeups() - w0) / wall)
    }

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        Pocket.snapshot = false
        Theme.Motion.reduceMotionOverride = false
    }

    override func tearDown() {
        Theme.Motion.reduceMotionOverride = nil
        Pocket.snapshot = false
        super.tearDown()
    }

    static var listening: PocketState { MotionFrameTests.state(.listening) }
    static var reading: PocketState { MotionFrameTests.state(.reading(MotionFrameTests.a)) }

    func testListeningNeverRedrawsTheWindowPerFrame() {
        let quiet = MotionFrameTests.Box(ListenCPUTests.listening)
        var spinning = false, sweeping = false
        let a = ListenCPUTests.measure(MotionFrameTests.WindowReadout(box: quiet), shown: { host in
            spinning = ListenCPUTests.find(ListenArcLayer.ArcView.self, in: host)?.arc.animation(forKey: "spin") != nil
            sweeping = ListenCPUTests.find(SweepLayer.BarView.self, in: host)?.bar.animation(forKey: "sweep") != nil
        })
        let reading = MotionFrameTests.Box(ListenCPUTests.reading)
        reading.meter.listening = true
        var phase: Float = 0
        var meterRan = false
        var drawn = 0
        let b = ListenCPUTests.measure(MotionFrameTests.WindowReadout(box: reading), shown: { host in
            guard let m = ListenCPUTests.find(LiveMeter.MeterView.self, in: host) else { return XCTFail("no meter in the window") }
            reading.meter.watch(ObjectIdentifier(reading)) { v in drawn += 1; m.draw(v) }
        }) {
            phase += 1
            reading.meter.hear(0.4 + 0.3 * sin(phase))
            meterRan = meterRan || reading.meter.running
        }
        reading.meter.unwatch(ObjectIdentifier(reading))
        reading.meter.listening = false
        let idle = MotionFrameTests.Box(PocketState())
        let c = ListenCPUTests.measure(MotionFrameTests.WindowReadout(box: idle))
        print("BENCH listening, no reading yet (lamp spin + sweep): \(a)")
        print("BENCH reading, meter at 20 Hz: \(b) (meter clock ran: \(meterRan), meter drawn \(drawn) times, test feed 20 Hz)")
        print("BENCH idle: \(c)")
        XCTAssertTrue(spinning, "the listening lamp is not spinning in the window")
        XCTAssertTrue(sweeping, "the running bar is not sweeping in the window")
        XCTAssertTrue(meterRan)
        XCTAssertGreaterThan(drawn, 20)
        XCTAssertLessThan(a.layoutsPerSecond, 5, "the listening lamp or sweep re-lays out the window every frame")
        XCTAssertLessThan(b.layoutsPerSecond, 5, "the level meter re-lays out the window on every tick")
    }
}
