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
}
