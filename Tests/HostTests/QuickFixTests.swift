import AppKit
import MK3Kit
import PanelKit
import XCTest
@testable import ControlLink
@testable import MK3LiveHost

final class QuickFixTests: XCTestCase {
    private func wire(_ face: PanelFace) -> [UInt8] { MK3DisplayProtocol.rgb565(from: face.render()) }

    private func decode<Value: Decodable>(_ type: Value.Type, _ fields: [String: Any]) throws -> Value {
        try JSONDecoder().decode(type, from: JSONSerialization.data(withJSONObject: fields))
    }

    private var clipFields: [String: Any] {
        [
            "name": "MIDI Pattern", "color": 0xFF8800, "isDrum": false,
            "loopStart": 0, "loopEnd": 8, "bar": 4, "minPitch": 48, "maxPitch": 72,
            "playing": false, "recording": false, "overdub": false, "beat": 2, "anchorNs": 1, "tempo": 120,
            "lanes": [], "notes": [[60, 1, 0.5, 100, 0]]
        ]
    }

    private func led(_ button: MK3Button, on host: MK3LiveHost.Host) -> UInt8 {
        host.ledFrame().buttons[button.whiteLEDAddr! - 1]
    }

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
        state.apply(try XCTUnwrap(delta.fields), changed: delta.changed)
        XCTAssertEqual(state.follow, false)
        XCTAssertEqual(state.canMakePlayable, true)
    }

    func testNewSessionClearsTrackStateAndGesture() {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "old"
        host.activePadMode = "Keys"
        host.volume = "0 dB"
        host.volumeValue.stringValue = host.volume
        host.generation = 42
        host.gesture = "volume"
        host.noteRepeater.setArpMode(true)
        host.noteRepeater.setClock(hostNs: 42, beat: 7, tempo: 230, running: true)
        host.beginSession("new")
        XCTAssertFalse(host.noteRepeater.isArp)
        XCTAssertEqual(host.session, "new")
        XCTAssertEqual(host.activePadMode, "Drum")
        XCTAssertEqual(host.volume, "")
        XCTAssertEqual(host.volumeValue.stringValue, "")
        XCTAssertEqual(host.generation, 0)
        XCTAssertNil(host.gesture)
    }

    func testFractionalKnobTurnsPreserveSignedRemainder() {
        var steps = StepAccumulator()
        XCTAssertEqual(steps.turn(1, span: 254), 0)
        XCTAssertEqual(steps.turn(2, span: 254), 1)
        XCTAssertEqual(steps.turn(-2, span: 254), 0)
        XCTAssertEqual(steps.turn(-1, span: 254), -1)
        XCTAssertEqual(steps.turn(1, span: 0), 0)
    }

    func testPadModeDeltaDistinguishesOmissionFromNull() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "pads"
        var state = try XCTUnwrap(decode(WireMessage.self, [
            "v": 1, "kind": "snapshot", "revision": 1, "padMode": "Keys",
            "selected": "Synth", "tempo": 120, "playing": false
        ]).fields)
        host.receiveSnapshot("pads", state: state)
        for changes: [String: Any] in [["tempo": 121], ["padMode": NSNull()]] {
            let delta = try decode(WireMessage.self, [
                "v": 1, "kind": "delta", "base": 1, "revision": 2, "changes": changes
            ])
            state.apply(try XCTUnwrap(delta.fields), changed: delta.changed)
            host.receiveSnapshot("pads", state: state, changed: delta.changed)
            let cleared = changes["padMode"] != nil
            XCTAssertEqual(state.padMode, cleared ? nil : "Keys")
            XCTAssertEqual(host.activePadMode, cleared ? "Drum" : "Keys")
        }
    }

    func testClipViewDeltaRetainsOmittedClipAndClearsExplicitNull() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "clip-test"
        let snapshot = try decode(WireMessage.self, [
            "v": 1, "kind": "snapshot", "revision": 1,
            "selected": "Synth", "tempo": 120, "playing": false, "padMode": "Keys",
            "page": ["mode": "Keys", "generation": 1], "clipView": clipFields
        ])
        XCTAssertTrue(snapshot.changed.contains(.clipView))
        var state = try XCTUnwrap(snapshot.fields)
        let original = try XCTUnwrap(state.clipView)
        XCTAssertEqual(original.notes, [[60, 1, 0.5, 100, 0]])
        host.receiveSnapshot("clip-test", state: state)
        XCTAssertEqual(host.clipView, original)

        func apply(_ changes: [String: Any], revision: Int) throws -> Bool {
            let message = try decode(WireMessage.self, [
                "v": 1, "kind": "delta", "base": revision - 1, "revision": revision, "changes": changes
            ])
            state.apply(try XCTUnwrap(message.fields), changed: message.changed)
            host.receiveSnapshot("clip-test", state: state)
            return message.changed.contains(.clipView)
        }

        XCTAssertFalse(try apply(["tempo": 122], revision: 2))
        XCTAssertEqual(host.statusContext().tempo, 122)
        XCTAssertEqual(host.clipView, original)
        XCTAssertTrue(try apply(["clipView": NSNull()], revision: 3))
        XCTAssertNil(host.clipView)
        guard case .clipView(nil, _, _, _, _, _) = host.liveFaces[1] else {
            return XCTFail("Keys should show the empty clip view after Live clears it")
        }

        var replacement = clipFields
        replacement["name"] = "Replacement"
        XCTAssertTrue(try apply(["clipView": replacement], revision: 4))
        XCTAssertEqual(host.clipView?.name, "Replacement")
        XCTAssertEqual(host.controls.page?.mode, "Keys")
    }

    func testDrumD6TogglesClipAndDetailWhileKeysAndChordsKeepClipDisplay() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "clip-test"
        func receive(_ mode: String, generation: Int, withClip: Bool = true) throws {
            var fields: [String: Any] = [
                "selected": "Drum Rack", "tempo": 120, "playing": false, "padMode": mode,
                "page": ["mode": mode, "generation": generation, "softLabels": ["", "", "", "", "Scale −", "Scale +", "Chords", "Device"],
                         "softKeys": [4, 5, 6, 7]],
                "drums": ["target": "Drum Rack", "status": "", "pads": []]
            ]
            if withClip { fields["clipView"] = clipFields }
            host.receiveSnapshot("clip-test", state: try decode(LiveState.self, fields))
        }
        func d6Pixels() -> [UInt8] {
            let pixels = wire(host.liveFaces[1])
            let stride = MK3DisplayProtocol.width * 2
            return (0..<30).flatMap { row in pixels[(row * stride + 240)..<(row * stride + 480)] }
        }

        try receive("Drum", generation: 1, withClip: false)
        guard case .drumDetail = host.liveFaces[1] else {
            return XCTFail("Drum should show pad details while no clip is available")
        }
        let emptyD6 = d6Pixels()
        XCTAssertEqual(led(.d6, on: host), 0)
        XCTAssertTrue(host.controls.button(.d6, down: true))
        XCTAssertTrue(host.controls.button(.d6, down: false))
        XCTAssertTrue(host.showClipOnDrum)

        try receive("Drum", generation: 2)
        guard case let .clipView(clip?, _, _, labels, active, _) = host.liveFaces[1] else {
            return XCTFail("Drum should open the clip view by default")
        }
        XCTAssertEqual(clip.name, "MIDI Pattern")
        XCTAssertEqual(labels[1], "Clip")
        XCTAssertEqual(active, [1])
        XCTAssertEqual(led(.d6, on: host), 63)
        XCTAssertTrue(host.controls.button(.d6, down: true))
        XCTAssertTrue(host.controls.button(.d6, down: false))
        guard case .drumDetail = host.liveFaces[1] else {
            return XCTFail("D6 should return to Drum pad details")
        }
        XCTAssertEqual(led(.d6, on: host), 28)
        let availableD6 = d6Pixels()
        XCTAssertNotEqual(availableD6, emptyD6)
        try receive("Drum", generation: 3, withClip: false)
        XCTAssertEqual(d6Pixels(), emptyD6)
        XCTAssertEqual(led(.d6, on: host), 0)
        XCTAssertTrue(host.controls.button(.d6, down: true))
        XCTAssertTrue(host.controls.button(.d6, down: false))
        try receive("Drum", generation: 4)
        XCTAssertFalse(host.showClipOnDrum)
        guard case .drumDetail = host.liveFaces[1] else {
            return XCTFail("Clip availability should preserve the user's pad detail preference")
        }
        XCTAssertEqual(d6Pixels(), availableD6)

        for (generation, mode) in [(5, "Keys"), (6, "Chords")] {
            try receive(mode, generation: generation)
            guard case let .controls(page, 0, _) = host.liveFaces[0],
                  case let .clipView(clip?, _, _, labels, _, _) = host.liveFaces[1] else {
                return XCTFail("\(mode) should show pads on the left and the clip on the right")
            }
            XCTAssertEqual(page.mode, mode)
            XCTAssertEqual(clip.name, "MIDI Pattern")
            XCTAssertEqual(labels, ["Scale −", "Scale +", "Chords", "Device"])
            XCTAssertEqual(led(.d6, on: host), 28)
        }
    }

    func testArrangePagesSelectSplitAndWideFacesAndLEDs() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "clip-test"
        let keys = try decode(LiveState.self, [
            "selected": "Synth", "tempo": 120, "playing": false, "arranger": true, "padMode": "Keys",
            "page": ["mode": "Keys", "generation": 1]
        ])
        host.receiveSnapshot("clip-test", state: keys)
        XCTAssertEqual(led(.arranger, on: host), 36)
        XCTAssertTrue(host.controls.button(.arranger, down: true))
        XCTAssertTrue(host.controls.waitingForMode)

        func receive(wide: Bool, dense: Bool, generation: Int) throws {
            let arrangement: [String: Any] = [
                "viewStart": 0, "viewBars": 8, "bar": 4, "trackOffset": 0, "totalTracks": 0,
                "dense": dense, "wide": wide, "loopOn": true, "loopStart": 0, "loopLength": 16,
                "playing": false, "recording": false, "beat": 0, "anchorNs": 1, "tempo": 120, "tracks": []
            ]
            var state = keys
            let active: [Int] = [2, 6] + (wide ? [4] : []) + (dense ? [5] : [])
            state.page = try decode(ControlPage.self, [
                "mode": "Arrange", "generation": generation, "arrange": arrangement,
                "softLabels": ["Fit Loop", "◀ Cue", "Cue ▶", "Set Cue", "Wide",
                               dense ? "6 rows" : "4 rows", "Loop", "Playhead"],
                "softActive": active
            ])
            state.clipView = wide ? nil : try decode(ClipViewData.self, clipFields)
            host.receiveSnapshot("clip-test", state: state)
        }

        try receive(wide: false, dense: false, generation: 2)
        XCTAssertFalse(host.controls.waitingForMode)
        XCTAssertEqual(host.activePadMode, "Keys")
        guard case let .controls(split, 0, _) = host.liveFaces[0],
              case let .clipView(clip?, _, _, labels, active, _) = host.liveFaces[1] else {
            return XCTFail("Split should show the Arrangement and the active MIDI clip")
        }
        XCTAssertEqual(split.arrange?.wide, false)
        XCTAssertEqual(clip.name, "MIDI Pattern")
        XCTAssertEqual(labels, ["Wide", "4 rows", "Loop", "Playhead"])
        XCTAssertEqual(active, [2])
        XCTAssertEqual(led(.arranger, on: host), 63)
        XCTAssertEqual(led(.d5, on: host), 28)
        XCTAssertEqual(led(.d6, on: host), 28)
        XCTAssertEqual(led(.d7, on: host), 63)

        try receive(wide: true, dense: true, generation: 3)
        guard case let .controls(left, 0, _) = host.liveFaces[0],
              case let .controls(right, 1, _) = host.liveFaces[1] else {
            return XCTFail("Wide should show the Arrangement across both panels")
        }
        XCTAssertTrue(left.arrange?.wide == true && left.arrange?.dense == true)
        XCTAssertEqual(right.arrange, left.arrange)
        XCTAssertEqual(led(.d5, on: host), 63)
        XCTAssertEqual(led(.d6, on: host), 63)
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

    func testPigmentsLabelsFollowTheDevicesStateIdAndArrangerEnablesDesktopRecord() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "s1"
        host.arranger = true
        host.updateDesktopControls()
        XCTAssertTrue(host.sessionRecord.isEnabled)

        host.pigmentsEditor.cacheMacroNames(["Timbre", "Space", "Motion", "Drive"], forID: "aaaaaaaaaaaa")
        host.pigmentsEditor.receive(device: PigmentsDevice(id: "aaaaaaaaaaaa", track: "Lead", count: 5, scope: "sound"))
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
        XCTAssertEqual(menu?.labels, ["1 bar", "2 bars", "4 bars", "8 bars", "To bar 1", "Punch", "Layer", "At playhead"])
        XCTAssertEqual(menu?.active, Set([2, 6]))
        let frame = host.ledFrame()
        let led: (MK3Button) -> UInt8 = { frame.buttons[$0.whiteLEDAddr! - 1] }
        XCTAssertEqual(led(.d3), 63)
        XCTAssertEqual(led(.d5), 28)
        XCTAssertEqual(led(.d6), 28)
        XCTAssertEqual(led(.d7), 63)
        XCTAssertEqual(led(.d8), 28)
    }

    func testPatternReleaseInArrangementNeverShiftsAndHeldEventsDoesNotQuantize() {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "s1"
        host.arranger = true
        var sent = [String]()
        host.controls.onCommand = { action, _ in sent.append(action) }
        var now: UInt64 = 1_000_000_000
        host.controls.clock = { now }

        // Quick tap of PATTERN in Arrangement View creates a clip and never sends loop.shift; long hold sends nothing.
        _ = host.controls.button(.pattern, down: true)
        now += 50_000_000
        XCTAssertFalse(host.controls.canLatchMenu(.pattern))
        _ = host.controls.button(.pattern, down: false)
        XCTAssertFalse(host.controls.patternHeld)
        XCTAssertEqual(sent, ["clip.create"])
        sent.removeAll()
        _ = host.controls.button(.pattern, down: true)
        now += PageControls.menuTapThresholdNS + 50_000_000
        XCTAssertTrue(host.controls.canLatchMenu(.pattern))
        XCTAssertFalse(host.controls.canLatchMenu(.events))
        _ = host.controls.button(.pattern, down: false)
        XCTAssertFalse(host.controls.canLatchMenu(.pattern))
        XCTAssertEqual(sent, [])

        // Quick tap of PATTERN in Session View DOES send clip.create; long hold does NOT.
        host.arranger = false
        _ = host.controls.button(.pattern, down: true)
        now += PageControls.menuTapThresholdNS + 50_000_000
        XCTAssertTrue(host.controls.canLatchMenu(.pattern))
        XCTAssertFalse(host.controls.canLatchMenu(.events))
        _ = host.controls.button(.pattern, down: false)
        XCTAssertFalse(host.controls.canLatchMenu(.pattern))
        XCTAssertEqual(sent, [])
        _ = host.controls.button(.pattern, down: true)
        now += 50_000_000
        _ = host.controls.button(.pattern, down: false)
        XCTAssertEqual(sent, ["clip.create"])

        // Holding EVENTS past tap threshold (just inspecting the menu) must NOT trigger quantize,
        // while a quick tap opens the editor.
        sent.removeAll()
        _ = host.controls.button(.events, down: true)
        now += PageControls.menuTapThresholdNS + 50_000_000
        _ = host.controls.button(.events, down: false)
        XCTAssertFalse(host.controls.eventsHeld)
        XCTAssertEqual(sent, [])
        _ = host.controls.button(.events, down: true)
        now += 50_000_000
        _ = host.controls.button(.events, down: false)
        XCTAssertEqual(sent, ["page.mode"])

        // Pigments retry result keeps result.message instead of discarding the target track name.
        host.handleResult(CommandResult(action: "browser.load_file", ok: true, message: "Loaded Pad → Track B",
                                        retry: false, fields: ["attempt": 2]))
        XCTAssertEqual(host.toast, "Loaded Pad → Track B")
        XCTAssertEqual(host.pigments.status, "Loaded Pad → Track B")
    }

    func testLauncherAndArrangementMenuCannotCompeteForInput() {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "launcher"
        host.arranger = true
        let controls = host.controls
        var actions = [String]()
        controls.onCommand = { action, _ in actions.append(action) }
        controls.button(.pattern, down: true)
        host.shiftHeld = true
        controls.button(.plugin, down: true)
        XCTAssertTrue(host.nativeEditor.launcherOpen)
        XCTAssertFalse(controls.patternHeld)
        controls.button(.pattern, down: false)
        controls.button(.pattern, down: true)
        controls.button(.d1, down: true)
        XCTAssertNil(host.statusContext().buttonMenu)
        controls.axis(1)
        controls.button(.navPush, down: true)
        XCTAssertTrue(host.nativeEditor.view(rows: []).menuTitle?.contains("Drift") == true)
        XCTAssertTrue(actions.isEmpty)
        controls.button(.d8, down: true)
        XCTAssertFalse(host.nativeEditor.launcherOpen)
    }

    func testArrangementChordsAndSplitPatternHUD() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "s1"
        var sent = [(String, [String: Any])]()
        host.controls.onCommand = { action, fields in sent.append((action, fields)) }

        // DUPLICATE + GROUP C duplicates track 2; tapping DUPLICATE duplicates the clip.
        _ = host.controls.button(.duplicate, down: true)
        _ = host.controls.button(.g3, down: true)
        _ = host.controls.button(.g3, down: false)
        _ = host.controls.button(.duplicate, down: false)
        _ = host.controls.button(.duplicate, down: true)
        _ = host.controls.button(.duplicate, down: false)
        XCTAssertEqual(sent.map(\.0), ["track.duplicate", "clip.duplicate"])
        XCTAssertEqual(sent[0].1["index"] as? Int, 2)

        // SHIFT + SCENE stamps scene to Arrangement; ERASE + REC retries while recording in Arrangement.
        sent.removeAll()
        host.arranger = true
        host.sessionRecordOn = true
        host.livePlaying = true
        host.shiftHeld = true
        _ = host.controls.button(.scene, down: true)
        _ = host.controls.button(.scene, down: false)
        host.shiftHeld = false
        _ = host.controls.button(.erase, down: true)
        _ = host.controls.button(.rec, down: true)
        _ = host.controls.button(.rec, down: false)
        _ = host.controls.button(.erase, down: false)
        XCTAssertEqual(sent.map(\.0), ["arrange.stamp_scene", "transport.retry_take"])

        // Hold PATTERN on Arrange keeps live timeline on Panel 0 and renders PatternHUD on Panel 1;
        // on Keys it renders PatternHUD on both panels.
        let arrangeState = try decode(LiveState.self, [
            "selected": "Keys", "tempo": 120, "playing": true, "arranger": true, "padMode": "Keys",
            "looper": ["bars": 4, "overdub": false, "grid": 2, "triplet": false, "strength": 100,
                       "gridLabel": "1/16", "recordQuantize": false, "loopStart": 4, "loopLength": 16,
                       "bar": 4, "playhead": 9.0, "punchIn": true, "punchOut": true],
            "page": ["mode": "Arrange", "generation": 1, "arrange": [
                "viewStart": 0, "viewBars": 8, "bar": 4, "trackOffset": 0, "totalTracks": 1,
                "dense": false, "wide": false, "loopOn": true, "loopStart": 4, "loopLength": 16,
                "playing": true, "recording": false, "beat": 9, "anchorNs": 1, "tempo": 120, "tracks": []
            ]]
        ])
        host.receiveSnapshot("s1", state: arrangeState)
        _ = host.controls.button(.pattern, down: true)
        guard case let .controls(leftArrange, 0, _) = host.liveFaces[0],
              case let .patternHUD(hudRight, 1, _) = host.liveFaces[1] else {
            return XCTFail("Arrange + Hold PATTERN should keep timeline on left and show HUD on right")
        }
        XCTAssertEqual(leftArrange.mode, "Arrange")
        XCTAssertEqual(hudRight.playheadLabel, "3.2")
        XCTAssertFalse(hudRight.overdub)
        XCTAssertTrue(hudRight.punchIn)

        _ = host.controls.button(.pattern, down: false)
        let keysState = try decode(LiveState.self, [
            "selected": "Keys", "tempo": 120, "playing": false, "arranger": true, "padMode": "Keys",
            "page": ["mode": "Keys", "generation": 2]
        ])
        host.receiveSnapshot("s1", state: keysState)
        _ = host.controls.button(.pattern, down: true)
        guard case .patternHUD(_, 0, _) = host.liveFaces[0],
              case .patternHUD(_, 1, _) = host.liveFaces[1] else {
            return XCTFail("Keys + Hold PATTERN should show PatternHUD on both panels")
        }
        _ = host.controls.button(.pattern, down: false)

        // SHIFT + PATTERN keeps the menu open after both buttons are released; PATTERN again closes it
        // without making a clip.
        var commands: [String] = []
        host.controls.onCommand = { action, _ in commands.append(action) }
        host.shiftHeld = true
        _ = host.controls.button(.pattern, down: true)
        host.shiftHeld = false
        _ = host.controls.button(.pattern, down: false)
        XCTAssertTrue(host.controls.patternHeld && host.controls.menuPinned)
        guard case .patternHUD = host.liveFaces[1] else { return XCTFail("SHIFT + PATTERN should pin the menu") }
        _ = host.controls.button(.pattern, down: true)
        _ = host.controls.button(.pattern, down: false)
        XCTAssertFalse(host.controls.patternHeld || host.controls.menuPinned)
        XCTAssertFalse(commands.contains("clip.create"))
    }

    func testLatchedNoteRepeatDoesNotHijackBrowserDisplayButtonsOrLEDs() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "nr-browser"

        let keysState = try decode(LiveState.self, [
            "selected": "Keys", "tempo": 120, "playing": false, "padMode": "Keys",
            "page": ["mode": "Keys", "generation": 1]
        ])
        host.receiveSnapshot("nr-browser", state: keysState)

        // Latch Note Repeat / Arp via SHIFT + NOTE REPEAT.
        host.shiftHeld = true
        _ = host.controls.button(.noteRepeat, down: true)
        _ = host.controls.button(.noteRepeat, down: false)
        host.shiftHeld = false
        XCTAssertTrue(host.noteRepeater.isEnabled)
        XCTAssertEqual(host.noteRepeater.status?.arp, "Up")

        // Switch to Browser: D1-D8 and their LEDs belong to Browser, not Note Repeat.
        let browserState = try decode(LiveState.self, [
            "selected": "MIDI 2", "tempo": 120, "playing": false, "padMode": "Keys",
            "page": [
                "mode": "Browser", "generation": 2, "title": "Wavetable",
                "softKeys": [6, 7],
                "softLabels": ["Places", "", "", "Open", "", "", "Stop", "Load"]
            ]
        ])
        host.receiveSnapshot("nr-browser", state: browserState)

        // Pressing D8 in Browser does NOT switch Arp direction from Up -> Up & down.
        _ = host.controls.button(.d8, down: true)
        _ = host.controls.button(.d8, down: false)
        XCTAssertEqual(host.noteRepeater.status?.arp, "Up")
        // Browser softKeys [6, 7] -> D3 off (0), D7 & D8 lit (28); Note Repeat would light D3 at 63!
        XCTAssertEqual(led(.d3, on: host), 0)
        XCTAssertEqual(led(.d8, on: host), 28)

        // On Keys, Note Repeat still owns D8 (switches Arp to Up & down) and LEDs.
        host.receiveSnapshot("nr-browser", state: keysState)
        _ = host.controls.button(.d8, down: true)
        _ = host.controls.button(.d8, down: false)
        XCTAssertEqual(host.noteRepeater.status?.arp, "Up & down")
        XCTAssertEqual(led(.d3, on: host), 63)
    }
}
