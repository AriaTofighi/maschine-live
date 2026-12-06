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

    func testVelocityCurvesSensitivityAndPerPadCalibration() {
        let soft = PadResponse(sensitivity: .medium, curve: .soft)
        let linear = PadResponse(sensitivity: .medium, curve: .linear)
        let hard = PadResponse(sensitivity: .medium, curve: .hard)
        let vSoft = VelocityMode.peak4ms.velocity(peak: 1400, response: soft)
        let vLin = VelocityMode.peak4ms.velocity(peak: 1400, response: linear)
        let vHard = VelocityMode.peak4ms.velocity(peak: 1400, response: hard)
        XCTAssertGreaterThan(vSoft, vLin)
        XCTAssertGreaterThan(vLin, vHard)

        // High sensitivity hits 127 well below ADC saturation and responds to light ghost taps.
        let high = PadResponse(sensitivity: .high, curve: .linear)
        XCTAssertEqual(VelocityMode.peak4ms.velocity(peak: 2800, response: high), 127)
        XCTAssertGreaterThan(VelocityMode.peak4ms.velocity(peak: 120, response: high), 1)

        // Simulated velocity-100 pressure round-trips cleanly across every sensitivity and curve.
        for sens in PadSensitivity.allCases {
            for curve in VelocityCurve.allCases {
                let response = PadResponse(sensitivity: sens, curve: curve)
                let simulated = response.pressure(forVelocity: 100, pad: 12)
                XCTAssertEqual(VelocityMode.peak4ms.velocity(peak: simulated, response: response, pad: 12), 100)
            }
        }

        // Per-pad calibration overrides global thresholds.
        var press = Array(repeating: 120, count: 16)
        var release = Array(repeating: 75, count: 16)
        var ceiling = Array(repeating: 3400, count: 16)
        press[5] = 60; release[5] = 35; ceiling[5] = 2000
        let calibrated = PadResponse(sensitivity: .standard, curve: .linear,
                                     calibration: PadCalibration(press: press, release: release, ceiling: ceiling))
        var bank = PadBank()
        bank.apply(calibrated)
        XCTAssertNotNil(bank.sample(5, pressure: 70))
        XCTAssertNil(bank.sample(6, pressure: 70))
        XCTAssertEqual(VelocityMode.peak4ms.velocity(peak: 2000, response: calibrated, pad: 5), 127)
    }

    func testEarlyPeakImmediateTouchDownCrosstalkAndAftertouch() {
        let pads = PerformancePads()
        pads.setVelocity(.peak8ms)
        pads.aftertouchSettleNS = 0 // allow immediate aftertouch verification in test
        var touchDowns = [Int]()
        var cancelled = [Int]()
        var edges = [(Int, Bool)]()
        pads.onTouchDown = { touchDowns.append($0) }
        pads.onTouchCancelled = { cancelled.append($0) }
        pads.onEdge = { edges.append(($0, $1)) }

        // 1. Immediate visual touch-down fires before peak window expires, and falling pressure triggers early peak.
        pads.sample(12, pressure: 400, flags: 0x1, hardware: true)
        XCTAssertEqual(touchDowns, [12])
        XCTAssertTrue(edges.isEmpty)
        pads.sample(12, pressure: 2200, flags: 0x4, hardware: true)
        XCTAssertTrue(edges.isEmpty)
        pads.sample(12, pressure: 2000, flags: 0x4, hardware: true) // dropped > 32 from peak -> fires immediately!
        XCTAssertEqual(edges.count, 1)
        XCTAssertEqual(edges[0].0, 12)
        XCTAssertEqual(edges[0].1, true)
        XCTAssertTrue(pads.snapshot.isSounding(12))

        // 2. Weak adjacent neighbor signal within 4 ms of strong hit on pad 12 is rejected as crosstalk.
        pads.sample(13, pressure: 150, flags: 0x4, hardware: true)
        pads.sample(13, pressure: 180, flags: 0x4, hardware: true)
        pads.sample(13, pressure: 120, flags: 0x4, hardware: true) // crests at 180 <= 0.18 * 2200 -> suppressed!
        XCTAssertFalse(pads.snapshot.isSounding(13))
        XCTAssertEqual(cancelled, [13])
        pads.sample(13, pressure: 0, flags: 0x2, hardware: true)

        // 3. Hardware Note-Off flag releases immediately even before pressure hits zero.
        pads.sample(12, pressure: 300, flags: 0x2, hardware: true)
        XCTAssertFalse(pads.snapshot.isSounding(12))
        XCTAssertEqual(edges.last?.0, 12)
        XCTAssertEqual(edges.last?.1, false)

        // 4. Polyphonic aftertouch deduplicates identical 7-bit values and clears on release.
        var bank = PadBank()
        bank.apply(.default)
        _ = bank.sample(12, pressure: 500)
        XCTAssertEqual(bank.aftertouch(12, value: 64), [0xA0, 36, 64])
        XCTAssertNil(bank.aftertouch(12, value: 64))
        XCTAssertEqual(bank.aftertouch(12, value: 90), [0xA0, 36, 90])
        _ = bank.sample(12, pressure: 0)
        XCTAssertNil(bank.aftertouch(12, value: 100))
    }

    func testSoftHardwareOnsetDoesNotSelfReleaseAndDoubleTrigger() {
        for sensitivity in PadSensitivity.allCases {
            for mode in [VelocityMode.firstContact, .peak4ms, .peak8ms] {
                let pads = PerformancePads()
                let response = PadResponse(sensitivity: sensitivity, curve: .linear)
                pads.setResponse(response)
                pads.setVelocity(mode)
                var edges = [(Int, Bool)]()
                pads.onEdge = { edges.append(($0, $1)) }

                let release = response.releaseThreshold(for: 12)
                let press = response.pressThreshold(for: 12)
                let subReleaseOnset = max(1, release - 10)
                let subReleaseRising = release
                let midValidOnset = release + max(1, (press - release) / 2)

                // Soft press starting below releaseLimit with hardware Note-On flag, then rising past pressLimit:
                // must NOT fire a premature ghost hit that immediately self-releases and double-triggers.
                pads.sample(12, pressure: subReleaseOnset, flags: 0x1, hardware: true)
                pads.sample(12, pressure: subReleaseRising, flags: 0x4, hardware: true)
                pads.sample(12, pressure: press + 20, flags: 0x4, hardware: true)
                pads.sample(12, pressure: press * 2 + 50, flags: 0x4, hardware: true)
                pads.sample(12, pressure: press * 2, flags: 0x4, hardware: true) // early-peak crest for peak modes
                pads.sample(12, pressure: 0, flags: 0x2, hardware: true)

                let noteOns = edges.filter { $0.0 == 12 && $0.1 }
                let noteOffs = edges.filter { $0.0 == 12 && !$0.1 }
                XCTAssertEqual(noteOns.count, 1, "Expected 1 note-on for \(sensitivity)/\(mode), got \(edges)")
                XCTAssertEqual(noteOffs.count, 1, "Expected 1 note-off for \(sensitivity)/\(mode), got \(edges)")

                // Soft press starting at hardware Note-On margin above releaseLimit must trigger cleanly once
                // and stay sounding on subsequent rising/steady samples without self-releasing.
                edges.removeAll()
                let done = DispatchSemaphore(value: 0)
                pads.onEdge = { pad, held in
                    edges.append((pad, held))
                    if pad == 12 && held { done.signal() }
                }
                pads.sample(12, pressure: midValidOnset, flags: 0x1, hardware: true)
                pads.sample(12, pressure: midValidOnset + 10, flags: 0x4, hardware: true)
                XCTAssertEqual(done.wait(timeout: .now() + 1), .success)
                XCTAssertTrue(pads.snapshot.isSounding(12), "Expected pad sounding for \(sensitivity)/\(mode)")
                pads.sample(12, pressure: press + 30, flags: 0x4, hardware: true)
                pads.sample(12, pressure: 0, flags: 0x2, hardware: true)
                XCTAssertEqual(edges.filter { $0.0 == 12 && $0.1 }.count, 1, "Double note-on for \(sensitivity)/\(mode)")
                XCTAssertEqual(edges.filter { $0.0 == 12 && !$0.1 }.count, 1, "Double note-off for \(sensitivity)/\(mode)")
            }
        }
    }

    func testHardwareNoteOffAbovePressThresholdDoesNotRetriggerOnReleaseTail() {
        let pads = PerformancePads()
        pads.setResponse(PadResponse(sensitivity: .medium, curve: .linear))
        pads.setVelocity(.peak8ms)
        var edges = [(Int, Bool)]()
        pads.onEdge = { edges.append(($0, $1)) }

        // 1. Sounding pad receives hardware Note-Off while pressure is still well above pressLimit (120).
        // Trailing Note-Off (0x3) and pressure tail (0x4) must NOT re-trigger a second hit.
        pads.sample(12, pressure: 400, flags: 0x1, hardware: true)
        pads.sample(12, pressure: 900, flags: 0x4, hardware: true)
        pads.sample(12, pressure: 800, flags: 0x4, hardware: true) // early peak -> Note-On #1
        XCTAssertEqual(edges.filter(\.1).count, 1)

        pads.sample(12, pressure: 300, flags: 0x2, hardware: true) // hardware Note-Off -> Note-Off #1
        pads.sample(12, pressure: 260, flags: 0x3, hardware: true) // duplicate Note-Off above pressLimit
        pads.sample(12, pressure: 250, flags: 0x4, hardware: true) // release tail > 2*pressLimit
        pads.sample(12, pressure: 180, flags: 0x4, hardware: true) // release tail > pressLimit
        XCTAssertFalse(pads.snapshot.isSounding(12))
        XCTAssertFalse(pads.busy)
        XCTAssertEqual(edges.filter(\.1).count, 1)
        XCTAssertEqual(edges.filter { !$0.1 }.count, 1)

        // 2. A fresh hardware Note-On (0x1) re-arms immediately even if no pressure==0 sample arrived.
        pads.sample(12, pressure: 500, flags: 0x1, hardware: true)
        pads.sample(12, pressure: 600, flags: 0x4, hardware: true)
        pads.sample(12, pressure: 550, flags: 0x4, hardware: true) // early peak -> Note-On #2
        XCTAssertEqual(edges.filter(\.1).count, 2)

        // 3. Hardware Note-Off arriving mid-peak while pressure > pressLimit also suppresses release tail,
        //    and dropping below releaseLimit re-arms normal threshold-based strikes.
        pads.sample(12, pressure: 0, flags: 0x2, hardware: true)
        edges.removeAll()

        pads.sample(12, pressure: 400, flags: 0x1, hardware: true) // enters peak window
        pads.sample(12, pressure: 280, flags: 0x2, hardware: true) // hardware Note-Off mid-peak -> 1 on + 1 off
        pads.sample(12, pressure: 260, flags: 0x4, hardware: true) // release tail -> ignored
        pads.sample(12, pressure: 200, flags: 0x4, hardware: true) // release tail -> ignored
        XCTAssertFalse(pads.busy)
        XCTAssertEqual(edges.filter(\.1).count, 1)
        XCTAssertEqual(edges.filter { !$0.1 }.count, 1)

        // Dropping below releaseLimit re-arms even without a 0x1 flag.
        pads.sample(12, pressure: 0, flags: 0x0, hardware: true)
        pads.sample(12, pressure: 400, flags: 0x4, hardware: true)
        pads.sample(12, pressure: 500, flags: 0x4, hardware: true)
        pads.sample(12, pressure: 440, flags: 0x4, hardware: true)
        XCTAssertEqual(edges.filter(\.1).count, 2)
    }
}
