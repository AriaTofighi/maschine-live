import AppKit
import MK3Kit
import PanelKit
import XCTest
@testable import ControlLink
@testable import MK3LiveHost

final class QuickFixTests: XCTestCase {
    private func wire(_ face: PanelFace) -> [UInt8] { MK3DisplayProtocol.rgb565(from: face.render()) }

    func testToastReplacesRightStatusLineAndForcesRedraw() throws {
        let plain = StatusContext(trackName: "Drums", playing: true, tempo: 120)
        var toasted = plain
        toasted.toast = "Select a MIDI clip to quantize"
        XCTAssertNotEqual(wire(.transport(playing: true, volume: "0 dB", status: plain)),
                          wire(.transport(playing: true, volume: "0 dB", status: toasted)))
        let page = try JSONDecoder().decode(ControlPage.self, from: Data(#"{"mode":"Device","generation":1,"rows":[]}"#.utf8))
        XCTAssertFalse(PanelFace.controls(page, panel: 1, status: toasted).rendersSame(as: .controls(page, panel: 1, status: plain)))
        // The left display doesn't show the toast, so it keeps its retained image.
        XCTAssertTrue(PanelFace.controls(page, panel: 0, status: toasted).rendersSame(as: .controls(page, panel: 0, status: plain)))
    }

    func testDrumOffersMakePlayableOnD8UnlessNoteRepeatOwnsTheButtons() {
        let plain = StatusContext(trackName: "Synth")
        var offer = plain
        offer.canMakePlayable = true
        XCTAssertNotEqual(wire(.transport(playing: false, volume: "0 dB", status: plain)),
                          wire(.transport(playing: false, volume: "0 dB", status: offer)))
        var repeating = plain
        repeating.noteRepeat = NoteRepeatStatus(division: 2, triplet: false, latched: false, arp: nil)
        var repeatingOffer = repeating
        repeatingOffer.canMakePlayable = true
        XCTAssertEqual(wire(.transport(playing: false, volume: "0 dB", status: repeating)),
                       wire(.transport(playing: false, volume: "0 dB", status: repeatingOffer)))
    }

    func testResultAndStateFieldsDecode() throws {
        let result = try JSONDecoder().decode(WireMessage.self, from: Data(
            #"{"v":1,"kind":"result","id":3,"ok":false,"message":"Waiting for Live to index the preset","retry":true}"#.utf8))
        XCTAssertEqual(result.message, "Waiting for Live to index the preset")
        XCTAssertEqual(result.retry, true)
        let snapshot = try JSONDecoder().decode(WireMessage.self, from: Data(
            #"{"v":1,"kind":"snapshot","revision":1,"follow":true,"canMakePlayable":true}"#.utf8))
        XCTAssertEqual(snapshot.fields?.follow, true)
        XCTAssertEqual(snapshot.fields?.canMakePlayable, true)
        var state = try XCTUnwrap(snapshot.fields)
        let delta = try JSONDecoder().decode(WireMessage.self, from: Data(
            #"{"v":1,"kind":"delta","base":1,"revision":2,"changes":{"follow":false}}"#.utf8))
        state.apply(try XCTUnwrap(delta.fields), drumsChanged: false, pageChanged: false)
        XCTAssertEqual(state.follow, false)
        XCTAssertEqual(state.canMakePlayable, true)
    }

    func testHostShowsCommandMessagesAsToasts() {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.handleResult(CommandResult(action: "clip.quantize", ok: false, message: "Select a MIDI clip to quantize",
                                        retry: false, fields: [:]))
        XCTAssertEqual(host.statusContext().toast, "Select a MIDI clip to quantize")
        host.handleResult(CommandResult(action: "transport.play", ok: true, message: nil, retry: false, fields: [:]))
        XCTAssertEqual(host.toast, "Select a MIDI clip to quantize", "a quiet success leaves the current toast")
    }

    func testMenuDrumAndRackButtonLEDsStayInSync() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "s1"
        host.canMakePlayable = true
        host.sound = try JSONDecoder().decode(ControlPage.self, from: Data(
            #"{"mode":"Device","generation":1,"scope":"Kit","track":"Drums","rows":[]}"#.utf8))
        let drumFrame = host.ledFrame()
        let led: (MK3LEDFrame, MK3Button) -> UInt8 = { frame, btn in
            frame.buttons[btn.whiteLEDAddr! - 1]
        }
        XCTAssertEqual(led(drumFrame, .d5), 63)
        XCTAssertEqual(led(drumFrame, .d8), 28)
        XCTAssertGreaterThan(led(drumFrame, .macroSet), 0)
        XCTAssertGreaterThan(led(drumFrame, .variation), 0)

        // Holding PATTERN lights the active bar length (2 bars -> D2) and Overdub/Layer (D8) and blanks D6/D7.
        _ = host.controls.button(.pattern, down: true)
        let menuFrame = host.ledFrame()
        XCTAssertEqual(led(menuFrame, .d2), 63)
        XCTAssertEqual(led(menuFrame, .d6), 0)
        XCTAssertEqual(led(menuFrame, .d8), 63)
    }

    func testSoundGenerationChangeBlocksHeldKnobTurnsUntilRetouched() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "s1"
        let keys = try JSONDecoder().decode(ControlPage.self, from: Data(#"{"mode":"Keys","generation":1}"#.utf8))
        let sound1 = try JSONDecoder().decode(ControlPage.self, from: Data(#"{"mode":"Device","generation":1,"rows":[]}"#.utf8))
        let sound2 = try JSONDecoder().decode(ControlPage.self, from: Data(#"{"mode":"Device","generation":2,"rows":[]}"#.utf8))
        host.sound = sound1
        host.controls.receive(keys)
        host.controls.receiveSound(sound1)
        _ = host.controls.button(.knobTouch1, down: true)
        XCTAssertTrue(host.controls.allowsHardwareTurn(0))
        host.sound = sound2
        host.controls.receiveSound(sound2)
        XCTAssertFalse(host.controls.allowsHardwareTurn(0))
        _ = host.controls.button(.knobTouch1, down: false)
        _ = host.controls.button(.knobTouch1, down: true)
        XCTAssertTrue(host.controls.allowsHardwareTurn(0))
    }

    func testPigmentsLabelsKeyByPerformanceTrackAndArrangerEnablesDesktopRecord() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "s1"
        host.arranger = true
        host.updateDesktopControls()
        XCTAssertTrue(host.sessionRecord.isEnabled)

        host.pigmentsMacros["Lead"] = ["Timbre", "Space", "Motion", "Drive"]
        host.pigmentsMacros["Bass"] = ["Sub", "Grit", "Filter", "Punch"]
        let sound = try JSONDecoder().decode(ControlPage.self, from: Data(
            #"{"mode":"Device","generation":1,"title":"Pigments","track":"Lead","rows":[{"label":"Macro 1","value":"0.5"}]}"#.utf8))
        XCTAssertEqual(host.pigmentsLabels(sound).rows?.first?.label, "Timbre")
    }

    func testArrangementPatternMenuHasBar1AndLoopEdgeOverlay() {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "s1"
        host.arranger = true
        host.looping = true
        host.looper = LoopSettings(bars: 4, overdub: true, loopStart: 8.0, loopLength: 16.0, bar: 4.0)
        XCTAssertEqual(host.looper.startBar, 3)
        XCTAssertEqual(host.looper.endBar, 6)
        _ = host.controls.button(.pattern, down: true)
        let menu = host.controls.buttonMenu(looper: host.looper, arranger: true, looping: true)
        XCTAssertEqual(menu?.labels, ["1 bar", "2 bars", "4 bars", "8 bars", "To bar 1", "Loop", "Layer", "At playhead"])
        XCTAssertEqual(menu?.active, Set([2, 5, 6]))
        let frame = host.ledFrame()
        let led: (MK3Button) -> UInt8 = { frame.buttons[$0.whiteLEDAddr! - 1] }
        XCTAssertEqual(led(.d3), 63)
        XCTAssertEqual(led(.d5), 28)
        XCTAssertEqual(led(.d6), 63)
        XCTAssertEqual(led(.d7), 63)
        XCTAssertEqual(led(.d8), 28)
    }
}
