import XCTest
import MK3Kit
import PadKit

final class InputTests: XCTestCase {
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
        XCTAssertEqual(deltas, [10, 20, -1, -19])
    }
}
