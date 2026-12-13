import MK3Kit
import PadKit
import PanelKit
import XCTest

final class PanelTests: XCTestCase {
    func testWaitingAnimationAdvancesOnThePanelCanvas() throws {
        let animation = try XCTUnwrap(WaitingAnimation.decode())
        WaitingAnimation.current = animation
        defer { WaitingAnimation.release() }
        let first = animation.sample(at: 0)
        let next = animation.sample(at: first.remaining)
        XCTAssertGreaterThan(first.remaining, 0)
        XCTAssertEqual(next.frame, first.frame + 1)
        func pixels(_ index: Int) -> [UInt8] {
            MK3DisplayProtocol.rgb565(from: PanelFace.waiting("Waiting for Live", frame: index).render())
        }
        XCTAssertTrue(pixels(first.frame) != pixels(next.frame))
    }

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
        let legend = StatusContext(legend: [LegendLine("SHIFT", "Help")])
        guard case let .controls(oldPage, _, _) = before else { return XCTFail() }
        assertRetainedFrames([.controls(oldPage, panel: 0, status: legend), .controls(page, panel: 0, status: legend)])
        _ = after.render(into: canvas, replacing: before)
        XCTAssertTrue(MK3DisplayProtocol.rgb565(from: canvas) == MK3DisplayProtocol.rgb565(from: after.render()))
    }

    func testClipPlayheadDirtyRegionsMatchFullRedraw() throws {
        for drum in [false, true] {
            let view = try clipView(drum: drum)
            let interpolated = try XCTUnwrap(view.playheadBeat(at: 1_250_000_000, clockOffset: 0))
            XCTAssertEqual(interpolated, 0.25, accuracy: 0.000001)
            func face(_ beat: Double?, snapshot: ClipViewData? = nil) -> PanelFace {
                .clipView(snapshot ?? view, playhead: beat, heldPitches: [36, 48], softLabels: ["Clip"], softActive: [0], status: nil)
            }
            let initial = face(15.9)
            let image = try XCTUnwrap(initial.render().makeImage())
            XCTAssertEqual(image.width, 480)
            XCTAssertEqual(image.height, 272)
            let refreshed = try clipView(drum: drum, anchor: 1_250_000_000)
            let current = face(interpolated, snapshot: refreshed)
            let sameColumn = face(interpolated + 0.001)
            XCTAssertTrue(current.rendersSame(as: sameColumn))
            assertRetainedFrames([initial, current, sameColumn, face(nil)])
        }
        let drum = PanelFace.clipView(try clipView(drum: true), playhead: nil, heldPitches: [], softLabels: [], softActive: [], status: nil)
        let melodic = PanelFace.clipView(try clipView(drum: false), playhead: nil, heldPitches: [], softLabels: [], softActive: [], status: nil)
        XCTAssertFalse(MK3DisplayProtocol.rgb565(from: drum.render()) == MK3DisplayProtocol.rgb565(from: melodic.render()))
    }

    func testPigmentsDirtyRegionsMatchFullFrames() {
        var before = SoundEditorView()
        before.tiles[2] = .init(state: .live, label: "Resonance", value: "25%", norm: 0.25)
        var after = before
        after.tiles[2].norm = 0.9
        after.tiles[2].value = "90%"
        after.visualization = .init(title: "Filter", detail: "Resonance")
        for panel in 0...1 {
            let old = PanelFace.pigmentsEditor(before, panel: panel, status: nil)
            let new = PanelFace.pigmentsEditor(after, panel: panel, status: nil)
            let canvas = old.render()
            for (prior, next) in [(old, new), (new, old)] {
                let regions = next.renderDirtyRegions(into: canvas, replacing: prior)
                XCTAssertEqual(regions.count, 1)
                XCTAssertEqual(regions.first?.x, panel == 0 ? 4..<476 : 238..<356)
                XCTAssertEqual(regions.first?.y, panel == 0 ? 92..<240 : 35..<123)
                XCTAssertTrue(MK3DisplayProtocol.rgb565(from: canvas) == MK3DisplayProtocol.rgb565(from: next.render()))
            }
        }
    }

    func testDrumLaneLabelsAreCenteredInTallRows() throws {
        func pixels(_ laneNames: [String]) throws -> [UInt8] {
            let view = try clipView(drum: true, laneNames: laneNames)
            let face = PanelFace.clipView(view, playhead: nil, heldPitches: [], softLabels: [], softActive: [], status: nil)
            return MK3DisplayProtocol.rgb565(from: face.render())
        }
        let labeled = try pixels(["Kick", "Snare"])
        let unlabeled = try pixels(["", ""])
        let changedRows = (68..<242).filter { row in
            let offset = row * MK3DisplayProtocol.width * 2
            let gutter = (offset + 20)..<(offset + 104)
            return labeled[gutter] != unlabeled[gutter]
        }
        // Two 87 px lanes start at y=68 and y=155.
        XCTAssertTrue(changedRows.contains(where: (100..<122).contains))
        XCTAssertTrue(changedRows.contains(where: (187..<209).contains))
        XCTAssertTrue(changedRows.allSatisfy { (100..<122).contains($0) || (187..<209).contains($0) })
    }

    func testArrangementSplitDenseAndWidePlayheads() throws {
        let splitPage = try arrangePage(dense: false, wide: false, tracks: 4)
        let emptyPage = try arrangePage(dense: false, wide: false, tracks: 0)
        let densePage = try arrangePage(dense: true, wide: false, tracks: 24)
        func pixels(_ page: ControlPage) -> [UInt8] {
            MK3DisplayProtocol.rgb565(from: PanelFace.controls(page, panel: 0).render())
        }
        XCTAssertFalse(pixels(splitPage) == pixels(emptyPage))
        XCTAssertFalse(pixels(splitPage) == pixels(densePage))
        XCTAssertTrue(pixels(densePage) == pixels(try arrangePage(dense: true, wide: false, tracks: 6)))
        let splitRight = PanelFace.clipView(try clipView(drum: false), playhead: nil, heldPitches: [],
                                          softLabels: ["Wide", "4 rows", "Loop", "Playhead"], softActive: [], status: nil)
        XCTAssertEqual(splitRight.render().height, PanelFace.controls(splitPage, panel: 0).render().height)

        let widePage = try arrangePage(dense: true, wide: true, tracks: 6)
        XCTAssertEqual(widePage.arrange?.column(at: 1_000_000_000, offset: nil), 479)
        for panel in [0, 1] {
            func face(_ column: Int?, snapshot: ControlPage? = nil) -> PanelFace {
                var page = snapshot ?? widePage
                page.arrangementColumn = column
                return .controls(page, panel: panel)
            }
            let refreshed = try arrangePage(dense: true, wide: true, tracks: 6, anchor: 1_250_000_000)
            XCTAssertTrue(face(479, snapshot: refreshed).rendersSame(as: face(479)))
            assertRetainedFrames([face(476), face(479, snapshot: refreshed), face(480), face(483), face(nil)])
        }
    }

    func testCompactPerformanceGridDrawsAllPadsOnLeft() throws {
        for mode in ["Keys", "Chords"] {
            func face(labels: [String], panel: Int) throws -> PanelFace {
                let data = try JSONSerialization.data(withJSONObject: [
                    "mode": mode, "generation": 1, "pads": labels
                ])
                return .controls(try JSONDecoder().decode(ControlPage.self, from: data), panel: panel)
            }
            let labels = (0..<16).map { "Pad \($0 + 1)" }
            let left = MK3DisplayProtocol.rgb565(from: try face(labels: labels, panel: 0).render())
            let right = MK3DisplayProtocol.rgb565(from: try face(labels: labels, panel: 1).render())
            for index in labels.indices {
                var changed = labels
                changed[index] = "C#m7"
                XCTAssertFalse(left == MK3DisplayProtocol.rgb565(from: try face(labels: changed, panel: 0).render()), "\(mode) pad \(index)")
                XCTAssertTrue(right == MK3DisplayProtocol.rgb565(from: try face(labels: changed, panel: 1).render()))
            }
        }
    }

    private func clipView(drum: Bool, anchor: UInt64 = 1_000_000_000, laneNames: [String] = ["Kick", "Snare"]) throws -> ClipViewData {
        let payload: [String: Any] = [
            "name": "Example", "color": 0x65A4FF, "minPitch": 34, "maxPitch": 47,
            "isDrum": drum, "playing": true, "recording": true, "overdub": false,
            "tempo": 120, "beat": 15.75, "bar": 4, "loopStart": 8, "loopEnd": 24, "anchorNs": anchor,
            "lanes": drum ? [["pitch": 36, "color": 0xFF5533, "name": laneNames[0]],
                             ["pitch": 38, "color": 0x65A4FF, "name": laneNames[1]]] : [],
            "notes": [[36, 0.25, 1.5, 100, 0], [38, 9.5, 3, 70, 1]]
        ]
        return try JSONDecoder().decode(ClipViewData.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    func testArrangementDrawsEightTrackRows() throws {
        let page = try arrangePage(dense: true, wide: false, tracks: 10, rows: 8)
        XCTAssertEqual(page.arrange?.rowCount, 8)
        XCTAssertEqual(try arrangePage(dense: true, wide: false, tracks: 4).arrange?.rowCount, 6, "older scripts send only dense")
        let eight = PanelFace.controls(page, panel: 0).render()
        let six = PanelFace.controls(try arrangePage(dense: true, wide: false, tracks: 10, rows: 6), panel: 0).render()
        XCTAssertFalse(MK3DisplayProtocol.rgb565(from: eight) == MK3DisplayProtocol.rgb565(from: six))
    }

    private func arrangePage(dense: Bool, wide: Bool, tracks: Int, rows: Int? = nil, anchor: UInt64 = 1_000_000_000) throws -> ControlPage {
        let entries: [[String: Any]] = (0..<tracks).map { index in
            ["name": "Track \(index + 1)", "color": 0xFF5522, "selected": index == 0, "mute": index == 1,
             "solo": index == 2, "arm": index == 0, "clips": [[24, 36, "Crossing", 0xFF5522, 1]]]
        }
        let payload: [String: Any] = [
            "mode": "Arrange", "generation": 1,
            "arrange": ["viewStart": 0, "viewBars": 8, "bar": 4, "trackOffset": 0, "totalTracks": tracks,
                        "dense": dense, "wide": wide, "loopOn": true, "loopStart": 4, "loopLength": 40,
                        "playing": true, "recording": false, "beat": 29, "anchorNs": anchor,
                        "tempo": 120, "tracks": entries].merging(rows.map { ["rows": $0] } ?? [:]) { $1 }
        ]
        return try JSONDecoder().decode(ControlPage.self, from: JSONSerialization.data(withJSONObject: payload))
    }

    private func assertRetainedFrames(_ frames: [PanelFace], file: StaticString = #filePath, line: UInt = #line) {
        guard let first = frames.first else { return }
        let canvas = first.render()
        for (before, after) in zip(frames, frames.dropFirst()) {
            let regions = after.renderDirtyRegions(into: canvas, replacing: before)
            XCTAssertLessThan(regions.reduce(0) { $0 + $1.pixelCount }, MK3DisplayProtocol.pixelCount / 20, file: file, line: line)
            let expected = MK3DisplayProtocol.rgb565(from: after.render())
            XCTAssertTrue(MK3DisplayProtocol.rgb565(from: canvas) == expected, file: file, line: line)
        }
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
        let legend = StatusContext(legend: [LegendLine("SHIFT", "Help")])
        assertRetainedFrames([kick, snare].map {
            .drumDetail(pad: $0, editTrack: "Drums", tempo: 120, playing: true, volume: "0", recordTarget: "", status: legend)
        })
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
        let legend = StatusContext(legend: [LegendLine("SHIFT", "Help")])
        assertRetainedFrames([0, 15].map { .drums(layout0, selectedIndex: $0, status: legend) })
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

    func testAudioClipViewAndRetainedPlayheadMatchFullRedraw() throws {
        let payload: [String: Any] = [
            "name": "Vox Loop", "color": 0x33AAFF, "minPitch": 0, "maxPitch": 127,
            "isDrum": false, "isAudio": true, "playing": true, "recording": false, "overdub": false,
            "tempo": 120, "beat": 1.0, "bar": 4, "loopStart": 0, "loopEnd": 8, "anchorNs": 1_000_000_000,
            "lanes": [], "notes": [], "gainText": "-3.0 dB", "pitchCoarse": 2, "warping": true, "looping": true
        ]
        var view = try JSONDecoder().decode(ClipViewData.self, from: JSONSerialization.data(withJSONObject: payload))
        view.waveform = Waveform(peaks: (0..<96).map { Float($0 % 10) / 10 }, seconds: 4.0)
        let first = PanelFace.clipView(view, playhead: 1.0, heldPitches: [], softLabels: [], softActive: [], status: nil)
        let second = PanelFace.clipView(view, playhead: 4.5, heldPitches: [], softLabels: [], softActive: [], status: nil)
        assertRetainedFrames([first, second])
    }

    func testArrangeHudCuesGroupBadgesAndPatternHudRenderCleanly() throws {
        let payload: [String: Any] = [
            "mode": "Arrange", "generation": 1,
            "arrange": [
                "viewStart": 0, "viewBars": 8, "bar": 4, "trackOffset": 0, "totalTracks": 1,
                "dense": false, "wide": false, "loopOn": true, "loopStart": 4, "loopLength": 16,
                "playing": true, "recording": false, "beat": 9, "anchorNs": 1_000_000_000, "tempo": 120,
                "cues": [[4, "Verse"], [16, "Chorus"]],
                "knobs": [["Position", "Bar 2"], ["Start", "Bar 2"], ["End", "Bar 5"], ["Playhead", "3.2"],
                          ["Zoom", "8 bars"], ["Scroll", "Bars 1–8"], ["Vol", "-3 dB"], ["Cutoff", "1.2 kHz"]],
                "tracks": [["name": "Lead", "color": 0x33AAFF, "selected": true, "mute": false,
                            "solo": false, "arm": true, "group": "A", "clips": [[4, 20, "Hook", 0x33AAFF, 1, false, true, 8]]]]
            ]
        ]
        let page = try JSONDecoder().decode(ControlPage.self, from: JSONSerialization.data(withJSONObject: payload))
        let plainStatus = StatusContext(trackName: "Lead", trackColor: 0x33AAFF, playing: true, tempo: 120,
                                        arranger: true, layering: false, punchIn: true, backToArranger: true,
                                        arrangeHudActive: false)
        var hudStatus = plainStatus
        hudStatus.arrangeHudActive = true
        hudStatus.touchedKnobs = [0]
        XCTAssertNotEqual(MK3DisplayProtocol.rgb565(from: PanelFace.controls(page, panel: 0, status: plainStatus).render()),
                          MK3DisplayProtocol.rgb565(from: PanelFace.controls(page, panel: 0, status: hudStatus).render()))

        let hud = PanelFace.PatternHUD(startBar: 2, endBar: 5, lengthBars: 4, loopStart: 4, loopLength: 16,
                                       bar: 4, playhead: 9, playheadLabel: "3.2", looping: true,
                                       overdub: false, punchIn: true, punchOut: true,
                                       cues: [.init(time: 4, name: "Verse")])
        for panel in [0, 1] {
            let img = try XCTUnwrap(PanelFace.patternHUD(hud, panel: panel, status: plainStatus).render().makeImage())
            XCTAssertEqual(img.width, 480)
            XCTAssertEqual(img.height, 272)
        }
    }
}
