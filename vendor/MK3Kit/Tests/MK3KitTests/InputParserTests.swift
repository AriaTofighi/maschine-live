import XCTest
@testable import MK3Kit

final class InputParserTests: XCTestCase {
    private func report01() -> [UInt8] {
        var r = [UInt8](repeating: 0, count: 42)
        r[0] = 0x01
        return r
    }

    private func has(_ events: [MK3Event], _ e: MK3Event) -> Bool { events.contains(e) }

    // MARK: Buttons

    func testConnectionSnapshotPreservesFirstPressAndFirstEncoderStep() {
        for prefixed in [true, false] {
            var p = MK3InputParser()
            var r = report01()
            r[11] = 15
            XCTAssertTrue(p.seedConnectionReport(prefixed ? r : Array(r.dropFirst())))
            r[6] = 0x20
            r[11] = 0
            XCTAssertEqual(p.parse(reportID: 1, bytes: r), [.button(.play, true), .encoder(1)])
            XCTAssertTrue(p.parseReport01(r).isEmpty)
            r[6] = 0
            XCTAssertEqual(p.parseReport01(r), [.button(.play, false)])
        }
    }

    func testHeldButtonDoesNotMaskAnotherPressOrFireOnRelease() {
        var p = MK3InputParser()
        var r = report01()
        r[6] = 0x40 // REC held while attaching
        XCTAssertTrue(p.seedConnectionReport(r))
        XCTAssertTrue(p.parseReport01(r).isEmpty)
        r[6] = 0x20 // Release REC and press PLAY together
        XCTAssertEqual(p.parseReport01(r), [.button(.play, true)])
        r[6] = 0x60
        XCTAssertEqual(p.parseReport01(r), [.button(.rec, true)])
        p.reset()
        XCTAssertTrue(p.seedConnectionReport(report01()))
        XCTAssertEqual(p.parseReport01(r), [.button(.play, true), .button(.rec, true)])
    }

    func testInvalidConnectionSnapshotFallsBackToPassiveBaseline() {
        var p = MK3InputParser()
        var r = report01()
        XCTAssertFalse(p.seedConnectionReport(Array(r.prefix(34))))
        r[0] = 2
        XCTAssertFalse(p.seedConnectionReport(r))
        r[0] = 1
        r[6] = 0x20
        XCTAssertTrue(p.parseReport01(r).isEmpty)
        XCTAssertFalse(p.seedConnectionReport(report01()))
        r[6] = 0
        XCTAssertTrue(p.parseReport01(r).isEmpty)
        r[6] = 0x20
        XCTAssertEqual(p.parseReport01(r), [.button(.play, true)])
    }

    func testFirstFrameSeedsBaselineWithoutEvents() {
        var p = MK3InputParser()
        var r = report01()
        r[6] = 0x20  // PLAY already held
        let events = p.parseReport01(r)
        XCTAssertFalse(events.contains { if case .button = $0 { return true } else { return false } })
    }

    func testPlayPressRelease() {
        var p = MK3InputParser()
        var r = report01()
        _ = p.parseReport01(r)
        r[6] = 0x20
        XCTAssertTrue(has(p.parseReport01(r), .button(.play, true)))
        r[6] = 0
        XCTAssertTrue(has(p.parseReport01(r), .button(.play, false)))
    }

    func testMultipleButtonsSameFrame() {
        var p = MK3InputParser()
        var r = report01()
        _ = p.parseReport01(r)
        r[2] = 0x02   // GROUP B
        r[1] = 0x40   // SHIFT
        let e = p.parseReport01(r)
        XCTAssertTrue(has(e, .button(.g2, true)))
        XCTAssertTrue(has(e, .button(.shift, true)))
    }

    func testIndicatorBitsIgnored() {
        var p = MK3InputParser()
        var r = report01()
        _ = p.parseReport01(r)
        r[1] = 0x02   // pedal-connected indicator bit (id 1)
        r[5] = 0x01   // microphone connected (id 32)
        let e = p.parseReport01(r)
        XCTAssertFalse(e.contains { if case .button = $0 { return true } else { return false } })
    }

    func testEveryButtonRawValueRoundTrips() {
        for b in MK3Button.allCases {
            XCTAssertEqual(MK3Button(rawValue: b.rawValue), b)
            XCTAssertLessThan(b.rawValue, 80)
        }
        XCTAssertEqual(MK3Button.g3.groupIndex, 2)
        XCTAssertNil(MK3Button.play.groupIndex)
        XCTAssertEqual(MK3Button.d5.displayButtonIndex, 4)
        XCTAssertEqual(MK3Button.knobTouch8.knobTouchIndex, 7)
        XCTAssertEqual(MK3Button.play.ledKind, .white)
        XCTAssertEqual(MK3Button.g1.ledKind, .indexed)
        XCTAssertEqual(MK3Button.mixer.ledKind, .none)
    }

    // MARK: 4D encoder

    func testEncoderDirectionAndWrap() {
        var p = MK3InputParser()
        var r = report01()
        _ = p.parseReport01(r)
        r[11] = 1
        XCTAssertTrue(has(p.parseReport01(r), .encoder(1)))
        r[11] = 15
        _ = p.parseReport01(r)  // 1→15 counter-clockwise
        r[11] = 0
        XCTAssertTrue(has(p.parseReport01(r), .encoder(1)), "15→0 wraps clockwise")
        r[11] = 15
        XCTAssertTrue(has(p.parseReport01(r), .encoder(-1)), "0→15 wraps counter-clockwise")
    }

    func testEncoderMultiStepPerReport() {
        var p = MK3InputParser()
        var r = report01()
        r[11] = 3
        _ = p.parseReport01(r)
        r[11] = 6                                        // +3
        XCTAssertEqual(p.parseReport01(r), [.encoder(1), .encoder(1), .encoder(1)])
        r[11] = 2                                        // 6→2 = -4
        XCTAssertEqual(p.parseReport01(r), Array(repeating: .encoder(-1), count: 4))
        r[11] = 14                                       // 2→14: raw +12, shortest path -4
        XCTAssertEqual(p.parseReport01(r), Array(repeating: .encoder(-1), count: 4))
        r[11] = 1                                        // 14→1: raw -13, shortest path +3
        XCTAssertEqual(p.parseReport01(r), Array(repeating: .encoder(1), count: 3))
        r[11] = 1                                        // unchanged → no events
        XCTAssertTrue(p.parseReport01(r).isEmpty)
        // The upper 4 bits carry something else and must be masked off
        r[11] = 0xF1
        XCTAssertTrue(p.parseReport01(r).isEmpty)
        r[11] = 0xF2
        XCTAssertEqual(p.parseReport01(r), [.encoder(1)])
    }

    // MARK: Knobs

    func testKnobFullTurnSensitivity() {
        var p = MK3InputParser()
        var r = report01()
        r[12] = 0x00; r[13] = 0x02   // 512 baseline (span 1000)
        _ = p.parseReport01(r)
        r[12] = 0x40; r[13] = 0x02   // +64 → 64 + 64*127/1000 ≈ 72
        XCTAssertTrue(has(p.parseReport01(r), .knobAbsolute(0, 72)))
    }

    func testKnobWrapAround() {
        var p = MK3InputParser()
        var r = report01()
        r[12] = 0xDE; r[13] = 0x03   // 990
        _ = p.parseReport01(r)
        r[12] = 0x0A; r[13] = 0x00   // 10 → +20
        let e = p.parseReport01(r)
        XCTAssertTrue(e.contains { if case .knobAbsolute(0, let v) = $0 { return (66...67).contains(v) } else { return false } })
    }

    func testKnobJitterDeadband() {
        var p = MK3InputParser()
        var r = report01()
        r[12] = 0x00; r[13] = 0x02
        _ = p.parseReport01(r)
        r[12] = 0x01                  // +1 raw
        XCTAssertTrue(p.parseReport01(r).isEmpty)
    }

    func testAuxSpanDoesNotChangeSlowScreenKnobWrap() {
        var parser = MK3InputParser()
        var report = report01()
        report[37] = 8  // Auxiliary knob above 1023.
        var steps = [Int]()
        parser.onKnobDelta = { i, delta, span in
            if i == 0 { XCTAssertEqual(span, 1000); steps.append(delta) }
        }
        for raw in [998, 999, 998, 999, 0, 1, 2] {
            report[12] = UInt8(raw & 255)
            report[13] = UInt8(raw >> 8)
            _ = parser.parseReport01(report)
        }
        XCTAssertEqual(steps, [2, 2])
    }

    func testAuxKnobsIndex8to10() {
        var p = MK3InputParser()
        var r = report01()
        r[36] = 0x00; r[37] = 0x02    // MIC 512
        _ = p.parseReport01(r)
        r[36] = 0x40; r[37] = 0x02
        XCTAssertTrue(has(p.parseReport01(r), .knobAbsolute(8, 72)))
    }

    // MARK: Touch strip

    func testStripNormalizeAndRelease() {
        var p = MK3InputParser()
        var r = report01()
        _ = p.parseReport01(r)
        r[30] = 0x00; r[31] = 0x02   // 512 within [60,960] ≈ halfway
        let e = p.parseReport01(r)
        XCTAssertTrue(e.contains { if case .strip(.some(let v)) = $0 { return v > 7500 && v < 9000 } else { return false } })
        r[30] = 0; r[31] = 0
        XCTAssertTrue(has(p.parseReport01(r), .strip(nil)))
    }

    // MARK: Pads

    func testPadPressPressureRelease() {
        var p = MK3InputParser()
        var r = [UInt8](repeating: 0, count: 64)
        r[0] = 0x02
        r[1] = 0; r[2] = 0x47; r[3] = 0xD0   // pad 0, pressure 2000, noise in the upper 4 bits
        var e = p.parseReport02(r)
        XCTAssertEqual(e, [.padDown(0, 2000)], "entries after the sentinel are ignored")
        XCTAssertEqual(p.padPressure[0], 2000)
        r[2] = 0x48; r[3] = 0x00             // 2048
        e = p.parseReport02(r)
        XCTAssertEqual(e, [.padPressure(0, 2048)])
        r[2] = 0x40; r[3] = 0x10             // 16 < 256
        e = p.parseReport02(r)
        XCTAssertEqual(e, [.padUp(0)])
        XCTAssertEqual(p.padPressure[0], 0)
    }

    func testPadZeroAfterAnotherPadAndBeforePadding() {
        var parser = MK3InputParser()
        XCTAssertEqual(parser.parseReport02([2, 5, 4, 0, 0, 4, 0, 0, 0, 0]),
                       [.padDown(5, 1024), .padDown(0, 1024)])
        XCTAssertEqual(parser.parseReport02([2, 5, 0, 0, 0, 0x40, 0, 0, 0, 0]),
                       [.padUp(5), .padUp(0)])
    }

    func testMultiplePadsSameFrame() {
        var p = MK3InputParser()
        var r = [UInt8](repeating: 0, count: 64)
        r[0] = 0x02
        r[1] = 3;  r[2] = 0x4F; r[3] = 0xFF   // 4095
        r[4] = 15; r[5] = 0x42; r[6] = 0x00   // 512
        let e = p.parseReport02(r)
        XCTAssertTrue(has(e, .padDown(3, 4095)))
        XCTAssertTrue(has(e, .padDown(15, 512)))
    }

    func testPadRawSampleExposesHardwareEventFlagsAndSurvivesReset() {
        var parser = MK3InputParser()
        var captured = [(Int, Int, Int)]()
        parser.onPadRawSample = { pad, pressure, flags in captured.append((pad, pressure, flags)) }
        _ = parser.parseReport02([2, 12, 0x11, 0x20, 12, 0x42, 0x00, 12, 0x20, 0x10])
        XCTAssertEqual(captured.count, 3)
        XCTAssertEqual(captured[0].0, 12); XCTAssertEqual(captured[0].1, 0x120); XCTAssertEqual(captured[0].2, 0x1)
        XCTAssertEqual(captured[1].0, 12); XCTAssertEqual(captured[1].1, 0x200); XCTAssertEqual(captured[1].2, 0x4)
        XCTAssertEqual(captured[2].0, 12); XCTAssertEqual(captured[2].1, 0x010); XCTAssertEqual(captured[2].2, 0x2)
        captured.removeAll()
        parser.reset()
        _ = parser.parseReport02([2, 3, 0x10, 0x80])
        XCTAssertEqual(captured.count, 1)
        XCTAssertEqual(captured[0].0, 3); XCTAssertEqual(captured[0].1, 0x080); XCTAssertEqual(captured[0].2, 0x1)
    }

    // MARK: Generic entry point

    func testParseAcceptsBareAndPrefixedBuffers() {
        var p = MK3InputParser()
        // Bare payload, 41 bytes
        var bare = [UInt8](repeating: 0, count: 41)
        _ = p.parse(reportID: 0x01, bytes: bare)
        bare[5] = 0x20                       // PLAY (byte 6 counting the id)
        XCTAssertTrue(has(p.parse(reportID: 0x01, bytes: bare), .button(.play, true)))
        // With prefix, 42 bytes
        var pre = [UInt8](repeating: 0, count: 42)
        pre[0] = 0x01
        XCTAssertTrue(has(p.parse(reportID: 0x01, bytes: pre), .button(.play, false)))
        // Unknown id
        XCTAssertTrue(p.parse(reportID: 0x7F, bytes: pre).isEmpty)
    }

    func testKnobSeedValue() {
        var p = MK3InputParser()
        XCTAssertEqual(p.knobValues, Array(repeating: 64, count: 11))
        p.setKnobValue(0, 10)
        p.setKnobValue(8, 200)   // clamped to 127
        XCTAssertEqual(p.knobValues[0], 10)
        XCTAssertEqual(p.knobValues[8], 127)
        var r = report01()
        r[12] = 0x00; r[13] = 0x02   // 512 baseline
        _ = p.parseReport01(r)
        r[12] = 0x40; r[13] = 0x02   // +64 → 10 + 8.1 ≈ 18
        XCTAssertTrue(has(p.parseReport01(r), .knobAbsolute(0, 18)))
        XCTAssertEqual(p.knobValues[0], 18)
        XCTAssertEqual(MK3Button.navPush.identifier, "navPush")
    }

    func testResetRestoresBaseline() {
        var p = MK3InputParser()
        var r = report01()
        _ = p.parseReport01(r)
        r[6] = 0x20
        _ = p.parseReport01(r)
        p.reset()
        r[6] = 0
        XCTAssertTrue(p.parseReport01(r).isEmpty, "the first report after reset only seeds the baseline")
    }
}
