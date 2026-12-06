import XCTest
import AVFoundation
import PanelKit
import PadKit

final class BrowserTests: XCTestCase {
    func testWaveformRetainsStereoPeakAndDuration() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".aiff")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 4800))
        buffer.frameLength = 4800
        for channel in 0..<2 {
            for i in 0..<4800 { buffer.floatChannelData![channel][i] = 0 }
        }
        buffer.floatChannelData![1][4799] = -0.75
        do {
            let file = try AVAudioFile(forWriting: url, settings: format.settings)
            try file.write(from: buffer)
        }
        let waveform = try XCTUnwrap(Waveform.read(url))
        XCTAssertEqual(waveform.seconds, 0.1, accuracy: 0.0001)
        XCTAssertEqual(waveform.peaks.count, 96)
        XCTAssertEqual(waveform.peaks.last, 0.75)
        XCTAssertNil(try Waveform.read(url, cancelled: { true }))
    }

    func testMappingsPersistAndRejectReservedOrOverlappingChords() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: file) }
        try ShortcutProfile.restore(file)
        // Group A–H select tracks 1–8 unless the user binds them.
        XCTAssertNil(try ShortcutProfile.read(file).match("g1", mode: "Mixer", shift: false))
        let binding = ["mode": "Device", "control": "g2", "modifier": "shift", "action": "edit.undo"]
        func write(_ items: [[String: String]]) throws {
            try JSONSerialization.data(withJSONObject: ["version": 1, "bindings": items]).write(to: file)
        }
        try write([binding])
        XCTAssertEqual(try ShortcutProfile.read(file).match("g2", mode: "Device", shift: true)?.action, "edit.undo")
        try write([binding, binding.merging(["mode": "*"]) { _, new in new }])
        XCTAssertThrowsError(try ShortcutProfile.read(file))
        for (control, modifier) in [("pad1","shift"), ("pad2","shift"), ("tap","none"), ("encoder","swing"), ("noteRepeat","none")] {
            try write([binding.merging(["control": control, "modifier": modifier]) { _, new in new }])
            XCTAssertThrowsError(try ShortcutProfile.read(file))
        }
    }
}
