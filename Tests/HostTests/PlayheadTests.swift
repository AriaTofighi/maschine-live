import XCTest
import MK3Kit
@testable import PanelKit

final class PlayheadTests: XCTestCase {
    private let second: UInt64 = 1_000_000_000

    private func assertRetained(_ frames: [PanelFace], file: StaticString = #filePath, line: UInt = #line) {
        guard let first = frames.first else { return }
        let canvas = first.render()
        for (before, after) in zip(frames, frames.dropFirst()) {
            let regions = after.renderDirtyRegions(into: canvas, replacing: before)
            XCTAssertLessThan(regions.reduce(0) { $0 + $1.pixelCount }, MK3DisplayProtocol.pixelCount / 6, file: file, line: line)
            XCTAssertTrue(MK3DisplayProtocol.rgb565(from: canvas) == MK3DisplayProtocol.rgb565(from: after.render()),
                          file: file, line: line)
        }
    }

    func testSmootherKeepsTheTempoLineThroughJitteryReadings() {
        var smoother = PlayheadSmoother()
        // 120 BPM: two beats a second. The second reading lands 0.1 beat late.
        XCTAssertEqual(smoother.beat(4, anchorNs: second, tempo: 120, playing: true), 4)
        let next = smoother.beat(6.1, anchorNs: 2 * second, tempo: 120, playing: true)
        XCTAssertEqual(next, 6.015, accuracy: 1e-9, "only part of the error is taken")
        XCTAssertEqual(smoother.beat(6.1, anchorNs: 2 * second, tempo: 120, playing: true), next, "a repeated reading changes nothing")
    }

    func testSmootherTakesJumpsLoopWrapsAndKeyChanges() {
        var smoother = PlayheadSmoother()
        _ = smoother.beat(4, anchorNs: second, tempo: 120, playing: true)
        XCTAssertEqual(smoother.beat(32, anchorNs: 2 * second, tempo: 120, playing: true), 32, "a relocate is taken as-is")
        // A 4-beat clip loop: 3.9 then 0.05 a twentieth of a second later is the same line, wrapped.
        var clip = PlayheadSmoother()
        _ = clip.beat(3.9, anchorNs: second, tempo: 120, playing: true, wrap: 4, key: 1)
        let wrapped = clip.beat(0.05, anchorNs: second + second / 20, tempo: 120, playing: true, wrap: 4, key: 1)
        XCTAssertEqual(wrapped.truncatingRemainder(dividingBy: 4), 0.0, accuracy: 0.01)
        // Switching clips (key change) takes the new clip's reading directly without blending from the old clip.
        XCTAssertEqual(clip.beat(0.2, anchorNs: second + second / 10, tempo: 120, playing: true, wrap: 4, key: 2), 0.2)
        // Song loop [8, 16): an early wrap reading stays inside [8, 16) instead of dipping below loopStart.
        var songLoop = PlayheadSmoother()
        _ = songLoop.beat(15.9, anchorNs: second, tempo: 120, playing: true, wrap: 8, loopStart: 8)
        let earlyWrap = songLoop.beat(8.01, anchorNs: second + second / 40, tempo: 120, playing: true, wrap: 8, loopStart: 8)
        XCTAssertGreaterThanOrEqual(earlyWrap, 8.0)
        XCTAssertLessThan(earlyWrap, 16.0)
        XCTAssertEqual(earlyWrap, 15.959, accuracy: 0.005)
        XCTAssertEqual(smoother.beat(9, anchorNs: 3 * second, tempo: 120, playing: false), 9, "stopped readings are exact")
    }

    private func rightStatusChange(_ status: StatusContext) -> StatusContext {
        var changed = status
        changed.tempo += 3
        changed.recordLabel = "REC · bar 3"
        changed.canCaptureMidi.toggle()
        return changed
    }

    func testGenerationAndSoftKeySetDoNotInvalidateVisiblePanel() throws {
        func face(_ generation: Int, _ active: [Int]?) throws -> PanelFace {
            var payload: [String: Any] = ["mode": "Device", "generation": generation]
            payload["softActive"] = active
            return .controls(try JSONDecoder().decode(ControlPage.self, from: JSONSerialization.data(withJSONObject: payload)), panel: 0)
        }
        XCTAssertTrue(try face(2, [3, 1, 1, 4]).rendersSame(as: face(1, [1, 3])))
        XCTAssertTrue(try face(2, [-1, 4]).rendersSame(as: face(1, nil)))
        XCTAssertFalse(try face(2, [1]).rendersSame(as: face(1, nil)))
    }

    func testPatternRulerAndPlayheadCardMovePartially() {
        let hud = PanelFace.PatternHUD(startBar: 1, endBar: 4, lengthBars: 4, loopStart: 0, loopLength: 16, bar: 4,
                                       playhead: 2, playheadLabel: "1.3", looping: true, overdub: false,
                                       punchIn: false, punchOut: false, cues: [.init(time: 4, name: "Verse")])
        var later = hud
        later.playhead = 3
        later.playheadLabel = "1.4"
        var wrapped = hud
        wrapped.playhead = 15
        wrapped.playheadLabel = "4.4"
        let status = StatusContext(playing: true)
        var untouched = status
        untouched.touchedKnobs = []
        var touched = untouched
        touched.touchedKnobs = [0]
        XCTAssertFalse(PanelFace.patternHUD(hud, panel: 1, status: touched)
            .rendersSame(as: .patternHUD(hud, panel: 1, status: untouched)))
        XCTAssertNotEqual(hud.playheadColumn, later.playheadColumn)
        XCTAssertTrue(PanelFace.patternHUD(later, panel: 0, status: status).movesOnlyPlayhead(after: .patternHUD(hud, panel: 0, status: status)))
        XCTAssertFalse(PanelFace.patternHUD(later, panel: 0, status: status).rendersSame(as: .patternHUD(hud, panel: 0, status: status)))
        assertRetained([
            .patternHUD(hud, panel: 0, status: status),
            .patternHUD(later, panel: 0, status: status),
            .patternHUD(wrapped, panel: 0, status: status)
        ])
        // The right display names the bar and beat, so a new beat redraws only the Playhead card, while a move within one skips redraw.
        XCTAssertTrue(PanelFace.patternHUD(later, panel: 0, status: rightStatusChange(status))
            .movesOnlyPlayhead(after: .patternHUD(hud, panel: 0, status: status)))
        XCTAssertFalse(PanelFace.patternHUD(later, panel: 1, status: rightStatusChange(status))
            .movesOnlyPlayhead(after: .patternHUD(hud, panel: 1, status: status)))
        var sameBeat = hud
        sameBeat.playhead = 2.4
        XCTAssertTrue(PanelFace.patternHUD(sameBeat, panel: 1, status: status).rendersSame(as: .patternHUD(hud, panel: 1, status: status)))
        XCTAssertFalse(PanelFace.patternHUD(later, panel: 1, status: status).rendersSame(as: .patternHUD(hud, panel: 1, status: status)))
        XCTAssertTrue(PanelFace.patternHUD(later, panel: 1, status: status).movesOnlyPlayhead(after: .patternHUD(hud, panel: 1, status: status)))
        assertRetained([
            .patternHUD(hud, panel: 1, status: status),
            .patternHUD(later, panel: 1, status: status)
        ])
    }

    func testEventsAndAutomationPlayheadsRenderPartiallyAndSkipEmptyEvents() throws {
        let notes: [Double] = [0.05, 0.1, 0.2, 1, 0.55, 0.15, 0.8, 0]
        let payload: [String: Any] = [
            "mode": "Channel", "workspace": "Events", "generation": 1, "title": "Events",
            "picture": notes,
            "rows": [["label": "Start", "value": "1.1"], ["label": "End", "value": "2.1"]]
        ]
        var page = try JSONDecoder().decode(ControlPage.self, from: JSONSerialization.data(withJSONObject: payload))
        let status = StatusContext(trackColor: 0x33AAFF, playing: true)
        for panel in [0, 1] {
            var a = page; a.eventsColumn = panel == 0 ? 40 : 500
            var b = page; b.eventsColumn = panel == 0 ? 44 : 504
            let old = PanelFace.controls(a, panel: panel, status: status)
            XCTAssertEqual(PanelFace.controls(b, panel: panel, status: rightStatusChange(status)).movesOnlyPlayhead(after: old), panel == 0)
            var recording = status
            recording.recording = true
            XCTAssertFalse(PanelFace.controls(b, panel: panel, status: recording).movesOnlyPlayhead(after: old))
            var c = page; c.eventsColumn = panel == 0 ? 420 : 880
            var off = page; off.eventsColumn = nil
            XCTAssertTrue(PanelFace.controls(b, panel: panel, status: status).movesOnlyPlayhead(after: .controls(a, panel: panel, status: status)))
            assertRetained([
                .controls(a, panel: panel, status: status),
                .controls(b, panel: panel, status: status),
                .controls(c, panel: panel, status: status),
                .controls(off, panel: panel, status: status)
            ])
        }
        // Empty Events clip (no picture -> rotary knobs) must not trigger playhead strips.
        page.picture = nil
        var emptyA = page; emptyA.eventsColumn = 40
        var emptyB = page; emptyB.eventsColumn = 80
        XCTAssertTrue(PanelFace.controls(emptyB, panel: 0, status: status).rendersSame(as: .controls(emptyA, panel: 0, status: status)))

        // Automation Session envelope draws a moving playhead on panel 1 only.
        let envPayload: [String: Any] = [
            "mode": "Channel", "workspace": "Automation", "generation": 2, "title": "Automation",
            "picture": [0.0, 1.0, 16.0] + (0..<64).map { Double($0) / 63.0 }
        ]
        let autoPage = try JSONDecoder().decode(ControlPage.self, from: JSONSerialization.data(withJSONObject: envPayload))
        var autoA = autoPage; autoA.eventsColumn = 460
        var autoB = autoPage; autoB.eventsColumn = 720
        XCTAssertTrue(PanelFace.controls(autoB, panel: 0, status: status).rendersSame(as: .controls(autoA, panel: 0, status: status)))
        XCTAssertTrue(PanelFace.controls(autoB, panel: 1, status: status).movesOnlyPlayhead(after: .controls(autoA, panel: 1, status: status)))
        assertRetained([
            .controls(autoA, panel: 1, status: status),
            .controls(autoB, panel: 1, status: status)
        ])
    }

    func testStepPlayheadUpdatesOnlyAffectedStepCells() throws {
        let payload: [String: Any] = [
            "mode": "Step", "generation": 1, "title": "C1 (36)", "subtitle": "Bar 1 · Page 1",
            "pads": (1...16).map { "\($0)" },
            "lights": ["root", "clip", "empty", "empty", "clip", "empty", "empty", "off",
                       "empty", "clip", "empty", "empty", "clip", "empty", "empty", "empty"],
            "velocities": [100, 90, 0, 0, 110, 0, 0, 0, 0, 80, 0, 0, 120, 0, 0, 0]
        ]
        let base = try JSONDecoder().decode(ControlPage.self, from: JSONSerialization.data(withJSONObject: payload))
        let status = StatusContext(trackColor: 0xFF6622, playing: true)
        var untouched = status
        untouched.touchedKnobs = []
        var touched = untouched
        touched.touchedKnobs = [0]
        XCTAssertFalse(PanelFace.controls(base, panel: 1, status: touched)
            .rendersSame(as: .controls(base, panel: 1, status: untouched)))
        var s0 = base; s0.stepPlayhead = 12
        var s1 = base; s1.stepPlayhead = 0
        var sNil = base; sNil.stepPlayhead = nil
        XCTAssertTrue(PanelFace.controls(s1, panel: 0, status: rightStatusChange(status))
            .movesOnlyPlayhead(after: .controls(s0, panel: 0, status: status)))
        XCTAssertTrue(PanelFace.controls(s1, panel: 0, status: status).movesOnlyPlayhead(after: .controls(s0, panel: 0, status: status)))
        XCTAssertFalse(PanelFace.controls(s1, panel: 0, status: status).rendersSame(as: .controls(s0, panel: 0, status: status)))
        XCTAssertTrue(PanelFace.controls(s1, panel: 1, status: status).rendersSame(as: .controls(s0, panel: 1, status: status)))
        assertRetained([
            .controls(s0, panel: 0, status: status),
            .controls(s1, panel: 0, status: status),
            .controls(sNil, panel: 0, status: status)
        ])
    }

    func testArrangePlayheadIgnoresHiddenKnobsAndMovesAboveHud() throws {
        func makeArrange(knobBeat: String, col: Int, label: String? = nil, wide: Bool = false) throws -> ControlPage {
            let payload: [String: Any] = [
                "mode": "Arrange", "generation": 1,
                "arrange": [
                    "viewStart": 0, "viewBars": 8, "bar": 4, "trackOffset": 0, "totalTracks": 2,
                    "dense": false, "wide": wide, "loopOn": true, "loopStart": 4, "loopLength": 16,
                    "playing": true, "recording": false, "beat": 9, "anchorNs": 1, "tempo": 120,
                    "cues": [[4, "Verse"], [16, "Chorus"]],
                    "knobs": [["Position", "Bar 2"], ["Start", "Bar 2"], ["End", "Bar 5"], ["Playhead", knobBeat]],
                    "tracks": [["name": "Lead", "color": 0x33AAFF, "selected": true, "mute": false,
                                "solo": false, "arm": true, "clips": [[4, 20, "Hook", 0x33AAFF, 1]]]]
                ]
            ]
            var page = try JSONDecoder().decode(ControlPage.self, from: JSONSerialization.data(withJSONObject: payload))
            page.arrangementColumn = col
            page.arrangePlayheadLabel = label
            return page
        }
        let noHud = StatusContext(playing: true, arrangeHudActive: false)
        let a = try makeArrange(knobBeat: "3.1", col: 140)
        let b = try makeArrange(knobBeat: "3.2", col: 144)
        XCTAssertTrue(PanelFace.controls(b, panel: 0, status: noHud).movesOnlyPlayhead(after: .controls(a, panel: 0, status: noHud)),
                      "beat change in hidden knobs[3] must not trigger full redraw")
        assertRetained([.controls(a, panel: 0, status: noHud), .controls(b, panel: 0, status: noHud)])

        let withHud = StatusContext(playing: true, touchedKnobs: [3], arrangeHudActive: true)
        var untouched = withHud
        untouched.touchedKnobs = []
        var touched = untouched
        touched.touchedKnobs = [6]
        XCTAssertFalse(PanelFace.controls(a, panel: 0, status: touched)
            .rendersSame(as: .controls(a, panel: 0, status: untouched)))
        let wideA = try makeArrange(knobBeat: "1", col: 580, label: "1", wide: true)
        let wideB = try makeArrange(knobBeat: "1", col: 584, label: "2", wide: true)
        XCTAssertTrue(PanelFace.controls(wideB, panel: 1, status: withHud)
            .movesOnlyPlayhead(after: .controls(wideA, panel: 1, status: withHud)))
        XCTAssertTrue(PanelFace.controls(b, panel: 0, status: rightStatusChange(noHud))
            .movesOnlyPlayhead(after: .controls(a, panel: 0, status: noHud)))
        let h1 = try makeArrange(knobBeat: "3.1", col: 140, label: "3.2")
        let h2 = try makeArrange(knobBeat: "3.1", col: 180, label: "3.2")
        XCTAssertTrue(PanelFace.controls(h2, panel: 0, status: withHud).movesOnlyPlayhead(after: .controls(h1, panel: 0, status: withHud)),
                      "playhead moves as strips above the knob HUD while label is unchanged")
        assertRetained([.controls(h1, panel: 0, status: withHud), .controls(h2, panel: 0, status: withHud)])
    }

    func testArrangePreviewFollowsSongAcrossClipEdgesAndBothLoops() throws {
        let timeline: [String: Any] = [
            "viewStart": 0, "viewBars": 8, "bar": 4, "trackOffset": 0, "totalTracks": 1,
            "dense": false, "wide": false, "loopOn": true, "loopStart": 4, "loopLength": 12,
            "playing": true, "recording": false, "beat": 2, "anchorNs": second, "tempo": 120,
            "targetStart": 4, "targetEnd": 14, "tracks": []
        ]
        let preview: [String: Any] = [
            "name": "MIDI Clip", "color": 0x33AAFF, "minPitch": 48, "maxPitch": 60,
            "isDrum": false, "playing": false, "recording": false, "overdub": false,
            "tempo": 120, "beat": 0, "bar": 4, "loopStart": 4, "loopEnd": 8, "anchorNs": second,
            "lanes": [], "notes": [], "looping": true, "arrangementOffset": 1
        ]
        let arrange = try JSONDecoder().decode(ArrangeData.self, from: JSONSerialization.data(withJSONObject: timeline))
        let clip = try JSONDecoder().decode(ClipViewData.self, from: JSONSerialization.data(withJSONObject: preview))
        let beats = (1...8).map { clip.playheadBeat(at: UInt64($0) * second, clockOffset: 0, arrangement: arrange) }
        XCTAssertEqual(beats, [nil, 1, 3, 1, 3, 1, nil, 1])
        XCTAssertEqual(clip.playheadBeat(at: 3 * second, clockOffset: 0), 0)
        assertRetained(beats.map { .clipView(clip, playhead: $0, heldPitches: [], softLabels: [], softActive: [], status: nil) })
    }

    func testEventsClockWrapsInsideTheClipAndNonLoopingClipClamps() throws {
        let clock = PlayheadClock(beat: 3, tempo: 120, playing: true, anchorNs: second, length: 4)
        XCTAssertEqual(clock.position(at: 2 * second, offset: 0), 1, accuracy: 1e-9)
        let stopped = PlayheadClock(beat: 3, tempo: 120, playing: false, anchorNs: second, length: 4)
        XCTAssertEqual(stopped.position(at: 2 * second, offset: 0), 3)

        let payload: [String: Any] = [
            "name": "OneShot", "color": 0x33AAFF, "minPitch": 48, "maxPitch": 60,
            "isDrum": false, "playing": true, "recording": false, "overdub": false,
            "tempo": 120, "beat": 3.5, "bar": 4, "loopStart": 0, "loopEnd": 4, "anchorNs": second,
            "lanes": [], "notes": [], "looping": false
        ]
        let clip = try JSONDecoder().decode(ClipViewData.self, from: JSONSerialization.data(withJSONObject: payload))
        XCTAssertEqual(clip.playheadBeat(at: 2 * second, clockOffset: 0), 4.0)
    }
}
