import XCTest
import MK3Kit
import PadKit
@testable import MK3LiveHost

final class InputTests: XCTestCase {
    func testAutosaveKeepsSeparateStoppedFullAndInProgressCaptures() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var files = [URL]()
        let trace = InputTrace(directory: root.appendingPathComponent("Captures")) { result in
            switch result {
            case .success(let url): files.append(url)
            case .failure(let error): XCTFail(error.localizedDescription)
            }
        }
        XCTAssertTrue(trace.toggle())
        trace.record(.pad, 12, 600)
        XCTAssertFalse(trace.toggle())
        XCTAssertTrue(trace.toggle())
        for _ in 0..<32768 { trace.record(.pad, 0, 20) }
        XCTAssertTrue(trace.counts.full)
        XCTAssertTrue(trace.toggle())
        trace.record(.pad, 15, 0)
        trace.finishAndWait()
        trace.finishAndWait()
        XCTAssertEqual(files.count, 3)
        XCTAssertEqual(Set(files).count, 3)
        let rows = try files.map { try String(contentsOf: $0, encoding: .utf8).components(separatedBy: "\n") }
        XCTAssertEqual(rows.map(\.count), [2, 32769, 2])
        XCTAssertEqual(rows.first?.first, "uptime_ns\tkind\tindex\tvalue\tspan")
        XCTAssertTrue(rows.first?.last?.hasSuffix("\tpad\t12\t600\t0") == true)
        XCTAssertTrue(rows.last?.last?.hasSuffix("\tpad\t15\t0\t0") == true)
    }

    func testPeakExpiresWithoutServicingMainAndDefersBankUntilRelease() {
        let pads = PerformancePads()
        pads.setVelocity(.peak4ms)
        let edge = DispatchSemaphore(value: 0)
        pads.onEdge = { _, held in if held { edge.signal() } }
        pads.sample(12, pressure: 1000)
        XCTAssertFalse(pads.bind(Array(repeating: 42, count: 16), deferWhileHeld: true))
        XCTAssertEqual(edge.wait(timeout: .now() + 1), .success)
        XCTAssertEqual(pads.snapshot.notes[12], 36)
        pads.sample(12, pressure: 0)
        XCTAssertEqual(pads.snapshot.notes[12], 42)
        pads.sample(13, pressure: 1500)
        pads.release(waitForRelease: true)
        pads.sample(13, pressure: 1800)
        XCTAssertFalse(pads.busy)
        pads.sample(13, pressure: 0)
        pads.setVelocity(.fixed)
        pads.sample(13, pressure: 500)
        XCTAssertTrue(pads.snapshot.isSounding(13))
    }

    func testShortcutConsumptionAndSharedNoteOwnership() {
        var bank = PadBank()
        XCTAssertEqual(bank.input(12, pressure: 1400, shift: true), .undo)
        XCTAssertNil(bank.input(12, pressure: 2000, shift: false))
        XCTAssertNil(bank.sample(12, pressure: 0))
        bank.setNotes(Array(repeating: 42, count: 16))
        XCTAssertEqual(bank.sample(12, pressure: 300), [0x90, 42, 100])
        XCTAssertNil(bank.sample(13, pressure: 300))
        bank.setNotes(Array(repeating: 68, count: 16))
        XCTAssertNil(bank.sample(12, pressure: 0))
        XCTAssertEqual(bank.releaseAll(waitForRelease: true), [[0x80, 42, 0]])
        XCTAssertNil(bank.sample(13, pressure: 2000))
        XCTAssertNil(bank.sample(13, pressure: 0))
        XCTAssertEqual(bank.sample(13, pressure: 300), [0x90, 68, 100])
        XCTAssertEqual(VelocityMode.peak2ms.velocity(peak: 4095, threshold: 256), 127)
    }

    func testBeatAnchorVisitsEveryPadAndExpires() throws {
        let json = #"{"ns":1000000000,"beat":2,"tempo":128,"start":2,"end":6,"pageStart":2,"width":0.25,"running":true}"#
        let clock = try JSONDecoder().decode(BeatAnchor.self, from: Data(json.utf8))
        for i in 0..<16 {
            // Re-anchor at the current beat as Live does during playback.
            let sample = json.replacingOccurrences(of: #""beat":2,"#, with: #""beat":"# + String(2.0 + Double(i) / 4) + ",")
            let update = try JSONDecoder().decode(BeatAnchor.self, from: Data(sample.utf8))
            XCTAssertEqual(update.hidPad(at: 1_010_000_000, offset: 10_000_000), PadBank.printedIndex(i))
        }
        XCTAssertEqual(clock.hidPad(at: 1_130_000_000, offset: 10_000_000), 13)
        XCTAssertNil(clock.hidPad(at: 2_000_000_000, offset: 0))
    }

    func testAllPadsAndDisconnect() {
        var bank = PadBank()
        for i in 0..<16 {
            let note = UInt8(36 + (3 - i / 4) * 4 + i % 4)
            XCTAssertEqual(bank.sample(i, pressure: 280), [0x90, note, 100])
            XCTAssertNil(bank.sample(i, pressure: 253))
            XCTAssertNil(bank.sample(i, pressure: 2000))
        }
        XCTAssertEqual(Set(bank.releaseAll().map { $0[1] }), Set(UInt8(36)...51))
        XCTAssertEqual(bank.releaseAll(), [])
    }

    func testRawPadSamplesRetainQuietHitsAndReleases() {
        var parser = MK3InputParser()
        var bank = PadBank()
        var pressures = [Int]()
        var notes = [[UInt8]]()
        parser.onPadSample = { pad, value in
            pressures.append(value)
            if let message = bank.sample(pad, pressure: value) { notes.append(message) }
        }
        for value in [90, 318, 250, 255, 140, 0] {
            _ = parser.parseReport02([2, 12, UInt8(value >> 8), UInt8(value & 255)])
        }
        XCTAssertEqual(pressures, [90, 318, 250, 255, 140, 0])
        XCTAssertEqual(notes, [[0x90, 36, 100], [0x80, 36, 0]])
    }

    func testKnobDeltaSurvivesSaturationWrapAndReset() {
        var parser = MK3InputParser()
        parser.setKnobValue(0, 127)
        var deltas = [Int]()
        parser.onKnobDelta = { i, d, _ in if i == 0 { deltas.append(d) } }
        var report = [UInt8](repeating: 0, count: 42)
        report[0] = 1
        for value in [980, 990, 10, 9, 990] {
            report[12] = UInt8(value & 255)
            report[13] = UInt8(value >> 8)
            _ = parser.parseReport01(report)
        }
        parser.reset()
        _ = parser.parseReport01(report)
        XCTAssertEqual(deltas, [10, 20, -20])
    }
}
