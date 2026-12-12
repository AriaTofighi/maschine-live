import ControlLink
import MK3Kit
import PanelKit
import PadKit
import AppKit
import XCTest
@testable import MK3LiveHost

/// scripts/benchmark.py runs these in release mode and combines samples with the Python replay.
final class PerformanceBenchmarks: XCTestCase {
    private var count: Int { Int(ProcessInfo.processInfo.environment["MK3_BENCH"] ?? "") ?? 8 }

    private func report(_ name: String, _ samples: [UInt64]) {
        XCTAssertEqual(samples.count, count)
        guard let path = ProcessInfo.processInfo.environment["MK3_BENCH_DIR"] else { return }
        let file = URL(fileURLWithPath: path).appendingPathComponent(name + ".json")
        XCTAssertNoThrow(try JSONEncoder().encode(samples).write(to: file))
    }

    func testMovingPlayhead() throws {
        let notes = (0..<256).map { i -> [Double] in
            [Double(i % 12 + 60), Double(i % 64) / 8, 0.1, 110, 0]
        }
        let fields: [String: Any] = [
            "notes": notes, "playing": true, "tempo": 120, "beat": 0, "bar": 4,
            "loopStart": 0, "loopEnd": 8, "name": "Test", "color": 12233, "isDrum": false,
            "recording": false, "overdub": false, "minPitch": 58, "maxPitch": 73, "anchorNs": 0, "lanes": []
        ]
        let clip = try JSONDecoder().decode(ClipViewData.self, from: JSONSerialization.data(withJSONObject: fields))
        func face(_ i: Int) -> PanelFace {
            .clipView(clip, playhead: Double(i % 110) / 14, heldPitches: [], softLabels: [], softActive: [], status: nil)
        }
        let canvas = MK3DisplayProtocol.makeCanvas(antialias: true)
        var previous = face(0)
        _ = previous.render(into: canvas)
        let full = MK3DisplayProtocol.makeCanvas(antialias: true)
        var samples = [UInt64](), redraw = [UInt64](), conversion = [UInt64]()
        var pixels = MK3DisplayProtocol.rgb565(from: canvas)
        var retained = pixels
        var dirty = [UInt64]()
        for i in 1...(count + 10) {
            let next = face(i)
            let start = DispatchTime.now().uptimeNanoseconds
            let regions = next.renderDirtyRegions(into: canvas, replacing: previous)
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            let beforeDirty = DispatchTime.now().uptimeNanoseconds
            MK3LiveHost.Host.convertRows(canvas, regions, into: &retained)
            let beforeFull = DispatchTime.now().uptimeNanoseconds
            _ = next.render(into: full)
            let beforeConversion = DispatchTime.now().uptimeNanoseconds
            MK3DisplayProtocol.rgb565(from: full, into: &pixels)
            let converted = DispatchTime.now().uptimeNanoseconds
            if i > 10 {
                dirty.append(beforeFull - beforeDirty)
                samples.append(elapsed)
                redraw.append(beforeConversion - beforeFull)
                conversion.append(converted - beforeConversion)
            }
            XCTAssertTrue(retained == pixels)
            XCTAssertFalse(regions.isEmpty)
            XCTAssertTrue(MK3DisplayProtocol.rgb565(from: canvas) == pixels)
            previous = next
        }
        report("playhead.256", samples)
        report("full.256", redraw)
        report("rgb565", conversion)
        report("rgb565.dirty", dirty)
    }

    func testPadAndLEDProcessing() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        var tracks = [[String: Any]]()
        for i in 0..<8 {
            tracks.append(["name": "Track \(i)", "selected": i == 2, "color": i * 123456, "arm": i == 2,
             "mute": i == 3, "solo": i == 1, "canArm": true, "isMidi": true])
        }
        host.tracks = try JSONDecoder().decode([TrackStrip].self, from: JSONSerialization.data(withJSONObject: tracks))
        let page: [String: Any] = ["mode": "Session", "generation": 1,
            "lights": Array(repeating: ["clip", "playing", "queued", "record"], count: 4).flatMap { $0 }]
        host.controls.receive(try JSONDecoder().decode(ControlPage.self, from: JSONSerialization.data(withJSONObject: page)))
        var bank = PadBank()
        let pitches = (0..<16).map { UInt8(36 + 4 * $0) }
        bank.setNotes(pitches, chords: pitches.map { [$0, $0+1, $0+2] })
        var previous = MK3LEDFrame.off
        var timings = [String: [UInt64]]()
        for i in 0..<(count + 10) {
            let start = DispatchTime.now().uptimeNanoseconds
            let velocity = VelocityMode.peak4ms.velocity(peak: 1024 + i % 1024, response: .default)
            let pad = i % 16
            let chord = bank.inputAll(pad, pressure: 1024, shift: false, velocity: velocity)
            let strike = DispatchTime.now().uptimeNanoseconds
            let lights = host.ledFrame(currentBank: bank)
            let changed = previous.report81 != lights.report81
            let compared = DispatchTime.now().uptimeNanoseconds
            let release = bank.inputAll(pad, pressure: 0, shift: false)
            let end = DispatchTime.now().uptimeNanoseconds
            previous = lights
            XCTAssertTrue(changed)
            XCTAssertEqual(chord.count, 3)
            XCTAssertEqual(release.count, 3)
            let burst = DispatchTime.now().uptimeNanoseconds
            var edges = 0
            for pressure in [1024, 0, 1024, 0] {
                for p in 0..<16 { edges += bank.inputAll(p, pressure: pressure, shift: false).count }
            }
            let finished = DispatchTime.now().uptimeNanoseconds
            XCTAssertEqual(edges, 192)
            XCTAssertTrue(bank.held.isEmpty)
            if i >= 10 {
                timings["chord.velocityOn", default: []].append(strike - start)
                timings["chord.off", default: []].append(end - compared)
                timings["chord.retrigger16x2", default: []].append(finished - burst)
                timings["led.sessionAndCompare", default: []].append(compared - strike)
            }
        }
        for (name, times) in timings { report(name, times) }
    }

    func testCommandToUpdatedVolume() throws { try volumeRoundTrip(loopback: false) }
    func testLoopbackVolume() throws { try volumeRoundTrip(loopback: true) }

    private func volumeRoundTrip(loopback: Bool) throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let key = dir.appendingPathComponent("key")
        let bridge = try LiveBridge(keyURL: key)
        let ready = expectation(description: "listener")
        let done = expectation(description: "all volume changes returned")
        var port: UInt16 = 0
        bridge.onListening = { port = $0; ready.fulfill() }
        let input = HardwareInput()
        var start: UInt64?
        var samples = [UInt64]()
        var waits = [UInt64]()
        let total = count + 4
        bridge.onTiming = { trace in
            guard trace["ok"] as? Bool == true, let arrived = trace["arrivedNs"] as? UInt64,
                  let applied = trace["applyNs"] as? UInt64, applied >= arrived else { return XCTFail("Invalid result") }
            waits.append(applied - arrived)
        }
        bridge.onUpdate = { [weak bridge] session, state, _ in
            let now = DispatchTime.now().uptimeNanoseconds
            if let start { samples.append(now - start) }
            XCTAssertEqual(state.volume, samples.count.isMultiple(of: 2) ? "0.5000" : "0.5079")
            guard samples.count < total else { done.fulfill(); return }
            let step = samples.count.isMultiple(of: 2) ? 1 : -1
            start = DispatchTime.now().uptimeNanoseconds
            input.deliverControl {
                bridge?.command("parameter.nudge", session: session, fields: [
                    "target": "volume", "generation": state.generation ?? -1, "gesture": "", "delta": step
                ])
            }
        }
        try bridge.start(port: 0)
        defer { bridge.stop() }
        wait(for: [ready], timeout: 3)
        let proc = Process()
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("virtual_live.py")
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-B", script.path, key.path, String(port), "--benchmark"]
        if loopback { proc.arguments?.append("--loopback") }
        try proc.run()
        defer { if proc.isRunning { proc.terminate() }; proc.waitUntilExit() }
        wait(for: [done], timeout: 8 + Double(count) * 0.04)
        let prefix = loopback ? "loopback" : "bridge"
        report(prefix + ".feedback", Array(samples.dropFirst(4)))
        report(prefix + ".decodeToApply", Array(waits.dropFirst(4)))
    }
}
