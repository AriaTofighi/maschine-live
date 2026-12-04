import MK3Kit
import PanelKit
import XCTest

final class PanelTests: XCTestCase {
    func testReusingCanvasAndPixelBufferPreservesEarlierPreview() throws {
        let canvas = MK3DisplayProtocol.makeCanvas(antialias: true)
        let first = PanelFace.track(name: "Drums", tempo: 120)
        let second = PanelFace.waiting("Waiting for Live")
        var pixels = [UInt8](repeating: 0, count: MK3DisplayProtocol.payloadBytes)
        let preview = try XCTUnwrap(first.render(into: canvas).makeImage())
        let old = MK3DisplayProtocol.rgb565(from: canvas)
        _ = second.render(into: canvas)
        MK3DisplayProtocol.rgb565(from: canvas, into: &pixels)
        XCTAssertEqual(pixels, MK3DisplayProtocol.rgb565(from: second.render()))
        XCTAssertEqual(MK3DisplayProtocol.rgb565(from: preview), old)
    }

    func testRetainedMeterRenderingMatchesFullRedraw() throws {
        let json = #"{"mode":"Mixer","generation":1,"rows":[{"label":"gyp Bass","value":"-3 dB","meter":7},{"label":"Kick","value":"0 dB","meter":1}]}"#
        var page = try JSONDecoder().decode(ControlPage.self, from: Data(json.utf8))
        let before = PanelFace.controls(page, panel: 0)
        let canvas = before.render()
        page.applyMeters([0, 8], generation: 1)
        let after = PanelFace.controls(page, panel: 0)
        _ = after.render(into: canvas, replacing: before)
        XCTAssertTrue(MK3DisplayProtocol.rgb565(from: canvas) == MK3DisplayProtocol.rgb565(from: after.render()))
    }

    func testUnclaimedDisplayCompletesBatchWithoutReportingUSBWrite() {
        let display = MK3DisplayEngine()
        let drained = expectation(description: "unclaimed batch drained")
        display.onFrameWritten = { _,_ in XCTFail("Unclaimed display reported a transfer") }
        display.clear()
        display.afterPendingTransfers { drained.fulfill() }
        wait(for: [drained], timeout: 2)
    }

    func testLiveChangesReachBothPreviewAndWireImages() throws {
        func pixels(_ face: PanelFace) throws -> [UInt8] {
            let canvas = face.render()
            let preview = try XCTUnwrap(canvas.makeImage())
            XCTAssertEqual(preview.width, 480)
            XCTAssertEqual(preview.height, 272)
            let wire = MK3DisplayProtocol.rgb565(from: canvas)
            XCTAssertEqual(MK3DisplayProtocol.rgb565(from: preview), wire)
            return wire
        }
        let left = try pixels(.track(name: "Drums", tempo: 120))
        XCTAssertTrue(try left == pixels(.track(name: "Drums", tempo: 120)))
        XCTAssertFalse(try left == pixels(.track(name: "Synth", tempo: 120)))
        XCTAssertFalse(try left == pixels(.track(name: "Drums", tempo: 128)))
        let right = try pixels(.transport(playing: true, volume: "-6 dB"))
        XCTAssertFalse(try right == pixels(.transport(playing: false, volume: "-6 dB")))
        XCTAssertFalse(try right == pixels(.transport(playing: true, volume: "-3 dB")))
    }
}
