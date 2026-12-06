import MK3Kit
import PadKit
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
        // Tempo and transport state live on the right display's status line.
        let playing = StatusContext(trackName: "Drums", playing: true, tempo: 120)
        var stopped = playing; stopped.playing = false
        var faster = playing; faster.tempo = 128
        let right = try pixels(.transport(playing: true, volume: "-6 dB", status: playing))
        XCTAssertFalse(try right == pixels(.transport(playing: false, volume: "-6 dB", status: stopped)))
        XCTAssertFalse(try right == pixels(.transport(playing: true, volume: "-6 dB", status: faster)))
        XCTAssertFalse(try right == pixels(.transport(playing: true, volume: "-3 dB", status: playing)))
    }

    func testRetainedDrumDetailRenderingMatchesFullRedraw() throws {
        func makePad(note: Int, name: String, occupied: Bool, selected: Bool, color: Int) throws -> DrumLayout.Pad {
            let json: [String: Any] = ["note": note, "name": name, "occupied": occupied,
                                       "selected": selected, "muted": false, "solo": false, "color": color]
            return try JSONDecoder().decode(DrumLayout.Pad.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let kick = try makePad(note: 36, name: "gyp Kick 808", occupied: true, selected: true, color: 0xFF4400)
        let snare = try makePad(note: 38, name: "Snare Rim", occupied: true, selected: false, color: 0x00AAFF)
        let empty = try makePad(note: 40, name: "", occupied: false, selected: false, color: 0)
        let first = PanelFace.drumDetail(pad: kick, editTrack: "Drums", tempo: 124.5, playing: true, volume: "-2.0 dB", recordTarget: "Session Record · Drums · Scene 1")
        let second = PanelFace.drumDetail(pad: snare, editTrack: "Drums", tempo: 124.5, playing: true, volume: "-2.0 dB", recordTarget: "Session Record · Drums · Scene 1")
        let third = PanelFace.drumDetail(pad: empty, editTrack: "Drums", tempo: 124.5, playing: true, volume: "-2.0 dB", recordTarget: "Session Record · Drums · Scene 1")

        let canvas = MK3DisplayProtocol.makeCanvas(antialias: true)
        var pixels = [UInt8](repeating: 0, count: MK3DisplayProtocol.payloadBytes)
        let fullRows = first.renderDirtyRows(into: canvas, replacing: nil)
        XCTAssertEqual(fullRows, 0..<MK3DisplayProtocol.height)
        MK3DisplayProtocol.rgb565(from: canvas, rows: fullRows, into: &pixels)

        let dirty2 = second.renderDirtyRows(into: canvas, replacing: first)
        XCTAssertLessThan(dirty2.upperBound, MK3DisplayProtocol.height)
        MK3DisplayProtocol.rgb565(from: canvas, rows: dirty2, into: &pixels)
        XCTAssertEqual(pixels, MK3DisplayProtocol.rgb565(from: second.render()))

        let dirty3 = third.renderDirtyRows(into: canvas, replacing: second)
        XCTAssertLessThan(dirty3.upperBound, MK3DisplayProtocol.height)
        MK3DisplayProtocol.rgb565(from: canvas, rows: dirty3, into: &pixels)
        XCTAssertEqual(pixels, MK3DisplayProtocol.rgb565(from: third.render()))
    }

    func testSessionGridChangeOnlyRedrawsAffectedPanel() throws {
        let basePads = (0..<16).map { "Clip \($0)" }
        let baseLights = Array(repeating: "clip", count: 16)
        let baseCols = ["T1", "T2", "T3", "T4"]
        func makePage(pads: [String], lights: [String], columns: [String]) throws -> ControlPage {
            let payload: [String: Any] = [
                "mode": "Session", "generation": 1, "title": "Session",
                "pads": pads, "lights": lights, "columns": columns,
                "footer": "1–4: launch scene · 5–8: stop track"
            ]
            return try JSONDecoder().decode(ControlPage.self, from: JSONSerialization.data(withJSONObject: payload))
        }
        let initial = try makePage(pads: basePads, lights: baseLights, columns: baseCols)
        var leftLights = baseLights
        leftLights[4] = "playing" // row 1, col 0 -> left panel only
        let leftChanged = try makePage(pads: basePads, lights: leftLights, columns: baseCols)
        XCTAssertFalse(PanelFace.controls(leftChanged, panel: 0).rendersSame(as: .controls(initial, panel: 0)))
        XCTAssertTrue(PanelFace.controls(leftChanged, panel: 1).rendersSame(as: .controls(initial, panel: 1)))

        var rightCols = baseCols
        rightCols[3] = "Synth" // col 3 -> right panel only
        let rightChanged = try makePage(pads: basePads, lights: baseLights, columns: rightCols)
        XCTAssertTrue(PanelFace.controls(rightChanged, panel: 0).rendersSame(as: .controls(initial, panel: 0)))
        XCTAssertFalse(PanelFace.controls(rightChanged, panel: 1).rendersSame(as: .controls(initial, panel: 1)))
    }

    func testRetainedDrumSelectionRenderingMatchesFullRedrawAndSkipsLiveEcho() throws {
        func makeLayout(liveSelected: Int) throws -> DrumLayout {
            let pads: [[String: Any]] = (0..<16).map { i in
                ["note": 36 + i, "name": i < 12 ? "Pad \(i + 1)" : "", "occupied": i < 12,
                 "selected": i == liveSelected, "muted": i == 2, "solo": i == 3, "color": 0x33AAFF]
            }
            let json: [String: Any] = ["target": "Drums", "status": "", "pads": pads]
            return try JSONDecoder().decode(DrumLayout.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let layout0 = try makeLayout(liveSelected: 0)
        let first = PanelFace.drums(layout0, selectedIndex: 0)
        let second = PanelFace.drums(layout0, selectedIndex: 15) // jump from occupied bottom-left to empty top-right
        let third = PanelFace.drums(layout0, selectedIndex: 5)

        let canvas = MK3DisplayProtocol.makeCanvas(antialias: true)
        var pixels = [UInt8](repeating: 0, count: MK3DisplayProtocol.payloadBytes)
        let initialRegions = first.renderDirtyRegions(into: canvas, replacing: nil)
        XCTAssertEqual(initialRegions.count, 1)
        MK3DisplayProtocol.rgb565(from: canvas, rows: 0..<MK3DisplayProtocol.height, into: &pixels)

        let regions2 = second.renderDirtyRegions(into: canvas, replacing: first)
        XCTAssertEqual(regions2.count, 2)
        XCTAssertLessThan(regions2.reduce(0) { $0 + $1.pixelCount }, MK3DisplayProtocol.pixelCount / 8)
        for region in regions2 { MK3DisplayProtocol.rgb565(from: canvas, rows: region.y, into: &pixels) }
        XCTAssertEqual(pixels, MK3DisplayProtocol.rgb565(from: second.render()))

        let regions3 = third.renderDirtyRegions(into: canvas, replacing: second)
        XCTAssertEqual(regions3.count, 2)
        for region in regions3 { MK3DisplayProtocol.rgb565(from: canvas, rows: region.y, into: &pixels) }
        XCTAssertEqual(pixels, MK3DisplayProtocol.rgb565(from: third.render()))

        // When Live echoes back selected=15 later, the left screen renders identically and skips redraw/USB.
        let layout15 = try makeLayout(liveSelected: 15)
        XCTAssertTrue(PanelFace.drums(layout15, selectedIndex: nil).rendersSame(as: second))
    }
}
