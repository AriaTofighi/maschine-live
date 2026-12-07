import Foundation
import MK3Kit
import PadKit
import PanelKit
import XCTest
@testable import MK3LiveHost

final class SongwritingTests: XCTestCase {
    func testPolyphonicChordBankReferenceCountsOverlappingNotes() {
        var bank = PadBank()
        var chords = Array(repeating: [UInt8](), count: 16)
        chords[12] = [60, 64, 67] // C major
        chords[13] = [64, 67, 71] // E minor (shares 64 & 67!)
        bank.setNotes(Array(repeating: 60, count: 16), chords: chords)

        let on1 = bank.inputAll(12, pressure: 2000, shift: false, velocity: 100)
        XCTAssertEqual(on1, [.midi([0x90, 60, 100]), .midi([0x90, 64, 100]), .midi([0x90, 67, 100])])

        // Pressing pad 13 only emits note 71 because 64 & 67 are already sounding
        let on2 = bank.inputAll(13, pressure: 2000, shift: false, velocity: 90)
        XCTAssertEqual(on2, [.midi([0x90, 71, 90])])
        XCTAssertEqual(bank.activePitches, [60, 64, 67, 71])

        // Releasing pad 12 only releases 60; 64 & 67 stay held by pad 13!
        let off1 = bank.inputAll(12, pressure: 0, shift: false)
        XCTAssertEqual(off1, [.midi([0x80, 60, 0])])

        // Releasing pad 13 releases 64, 67, and 71
        let off2 = bank.inputAll(13, pressure: 0, shift: false)
        XCTAssertEqual(off2, [.midi([0x80, 64, 0]), .midi([0x80, 67, 0]), .midi([0x80, 71, 0])])
        XCTAssertTrue(bank.activePitches.isEmpty)
    }

    func testDeviceTouchedKnobOnlyRedrawsOwnPanel() throws {
        let json = """
        {"mode":"Device","generation":3,"title":"Drift","activeBank":0,"banks":["Main","Filter"],
         "softLabels":["Main","Filter","","","","","",""],
         "rows":[
          {"label":"Osc 1","value":"Saw","norm":0.2,"bipolar":false,"quantized":true,"disabled":false},
          {"label":"LP Freq","value":"1.2 kHz","norm":0.6,"bipolar":false,"quantized":false,"disabled":false},
          {"label":"Detune","value":"+4 ct","norm":0.55,"bipolar":true,"quantized":false,"disabled":false},
          {"label":"Reso","value":"25%","norm":0.25,"bipolar":false,"quantized":false,"disabled":false},
          {"label":"Attack","value":"12 ms","norm":0.1,"bipolar":false,"quantized":false,"disabled":false}
         ]}
        """
        let page = try JSONDecoder().decode(ControlPage.self, from: Data(json.utf8))
        let idle = StatusContext(trackName: "Lead", trackColor: 0x33AAFF, padMode: "Chords", playing: true, tempo: 124)
        var touchedRight = idle
        touchedRight.touchedKnobs = [4] // Knob 5 -> right panel only

        XCTAssertTrue(PanelFace.controls(page, panel: 0, status: touchedRight).rendersSame(as: .controls(page, panel: 0, status: idle)))
        XCTAssertFalse(PanelFace.controls(page, panel: 1, status: touchedRight).rendersSame(as: .controls(page, panel: 1, status: idle)))

        // Both panels render clean 480x272 images
        let leftImg = try XCTUnwrap(PanelFace.controls(page, panel: 0, status: touchedRight).render().makeImage())
        let rightImg = try XCTUnwrap(PanelFace.controls(page, panel: 1, status: touchedRight).render().makeImage())
        XCTAssertEqual(leftImg.width, 480)
        XCTAssertEqual(rightImg.height, 272)
    }

    func testPigmentsNKSFParserAndBrowserRender() throws {
        let sample = URL(fileURLWithPath: "/Library/Arturia/Pigments/Third Party/Native Instruments/presets/Bladepunk.nksf")
        guard FileManager.default.fileExists(atPath: sample.path) else { return }
        let previews = sample.deletingLastPathComponent().appendingPathComponent(".previews")
        let preset = try XCTUnwrap(PigmentsLibrary.parseNKSF(url: sample, previewsDir: previews))
        XCTAssertEqual(preset.name, "Bladepunk")
        XCTAssertFalse(preset.types.isEmpty)
        XCTAssertNotNil(preset.previewPath)
        XCTAssertEqual(preset.macroNames.count, 4)
        XCTAssertEqual(preset.macroNames[0], "Timbre")

        let view = PigmentsBrowserView(
            rows: [.init(name: preset.name, subtitle: preset.primaryType, selected: true)],
            totalCount: 1821, selectedIndex: 0,
            typeFilter: "All Types", charFilter: "All Chars", bankFilter: "All Banks",
            presetName: preset.name, author: preset.author, bank: preset.bank,
            types: preset.types, characters: preset.characters, macroNames: preset.macroNames,
            comment: preset.comment, autoPreview: true, status: "Previewing", canLoad: true
        )
        let left = try XCTUnwrap(PanelFace.pigmentsBrowser(view, detail: false, waveform: nil).render().makeImage())
        let right = try XCTUnwrap(PanelFace.pigmentsBrowser(view, detail: true, waveform: nil).render().makeImage())
        XCTAssertEqual(left.width, 480)
        XCTAssertEqual(right.height, 272)
    }
}

final class NoteRepeatTests: XCTestCase {
    func testArpOrdersHeldNotes() {
        let held: [UInt8] = [67, 60, 64, 60]
        XCTAssertEqual(NoteRepeater.arpOrder(held, style: .up), [60, 64, 67])
        XCTAssertEqual(NoteRepeater.arpOrder(held, style: .down), [67, 64, 60])
        XCTAssertEqual(NoteRepeater.arpOrder(held + [72], style: .upDown), [60, 64, 67, 72, 67, 64])
        XCTAssertEqual(NoteRepeater.arpOrder([60, 64], style: .upDown), [60, 64])
    }

    func testRatesAndGridAlignment() {
        XCTAssertEqual(NoteRepeater.beats(division: 2, triplet: false), 0.25)
        XCTAssertEqual(NoteRepeater.beats(division: 3, triplet: true), 0.125 * 2 / 3, accuracy: 1e-9)
        // At 120 BPM a beat is 0.5 s: from beat 1.1 the next 1/16 line is 1.25, 75 ms away.
        XCTAssertEqual(NoteRepeater.secondsToGrid(beat: 1.1, step: 0.25, tempo: 120), 0.075, accuracy: 1e-9)
        // A line under 4 ms away is skipped so the first hit and the grid don't double up.
        XCTAssertEqual(NoteRepeater.secondsToGrid(beat: 1.249, step: 0.25, tempo: 120), 0.1255, accuracy: 1e-9)
    }

    func testFirstHitNeverGetsASliverOfANote() {
        // Live stopped: the second pulse is one full 1/16 (125 ms at 120 BPM) after the hit.
        XCTAssertEqual(NoteRepeater.delayAfterHit(beat: nil, step: 0.25, tempo: 120), 0.125, accuracy: 1e-9)
        // Just before a grid line (1.24): the hit takes that line, so the next pulse is at 1.5.
        XCTAssertEqual(NoteRepeater.delayAfterHit(beat: 1.24, step: 0.25, tempo: 120), 0.13, accuracy: 1e-9)
        // Just after a grid line (1.26): the hit is that line played late; the next pulse is at 1.5.
        XCTAssertEqual(NoteRepeater.delayAfterHit(beat: 1.26, step: 0.25, tempo: 120), 0.12, accuracy: 1e-9)
        // Halfway between lines it never drops under half a step.
        XCTAssertGreaterThanOrEqual(NoteRepeater.delayAfterHit(beat: 1.374, step: 0.25, tempo: 120), 0.0625)
    }

    /// Holds Note Repeat at a slow rate (1/4 at 30 BPM: 2 s a step), hits a pad, and returns the MIDI sent
    /// in the next 150 ms, long before the timer's second pulse.
    private func messagesAfterFirstHit(arp: Bool) -> [[UInt8]] {
        let repeater = NoteRepeater()
        let lock = NSLock()
        var sent = [[UInt8]]()
        repeater.setOutput { bytes in lock.withLock { sent.append(bytes) } }
        repeater.setArpMode(arp)
        repeater.setTempo(30)
        repeater.setDivision(0)
        repeater.setHeld(true, shift: false)
        repeater.updatePad(0, pitches: [36], velocity: 100, down: true)
        let waited = expectation(description: "first hit")
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { waited.fulfill() }
        wait(for: [waited], timeout: 1)
        let out = lock.withLock { sent }
        repeater.stopAll()
        return out
    }

    func testDrumFirstHitSoundsImmediately() {
        XCTAssertEqual(messagesAfterFirstHit(arp: false).filter { $0[0] == 0x90 }, [[0x90, 36, 100]])
    }

    func testArpFirstHitSoundsImmediately() {
        XCTAssertEqual(messagesAfterFirstHit(arp: true).filter { $0[0] == 0x90 }, [[0x90, 36, 100]])
    }

    func testStatusReflectsArpAndLatch() {
        let repeater = NoteRepeater()
        XCTAssertNil(repeater.status)
        repeater.setArpMode(true)
        repeater.setDivision(1)
        repeater.toggleTriplet()
        repeater.setArpStyle(.down)
        repeater.toggleLatch()
        XCTAssertEqual(repeater.status, NoteRepeatStatus(division: 1, triplet: true, latched: true, arp: "Down"))
        XCTAssertEqual(repeater.status?.rateLabel, "1/8T")
        repeater.toggleLatch()
        XCTAssertNil(repeater.status)
    }
}
