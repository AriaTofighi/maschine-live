import AppKit
import ControlLink
import XCTest
import MK3Kit
import PadKit
import PanelKit
@testable import MK3LiveHost

final class ControllerFeedbackTests: XCTestCase {
    func testReselectingDrumKeepsDirectPadDelivery() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "test"
        host.controls.receive(try page("Drum", 1))
        host.handleButton(.padMode, down: true)
        host.handleButton(.padMode, down: false)
        XCTAssertFalse(host.controls.waitingForMode)
        XCTAssertTrue(host.input.deliverPerformance {})
        XCTAssertFalse(host.controls.pad(0, pressure: 1024, flags: 1, hardware: true))
    }

    func testFixedVelocityButtonRestoresDynamicSelection() {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.buildInterface()
        defer { host.window.close() }
        XCTAssertEqual(host.velocityChoice.titleOfSelectedItem, "Peak · 4 ms")
        XCTAssertTrue(host.panels.isRegionWritesEnabled)
        for mode in [VelocityMode.peak8ms, .peak4ms, .peak2ms, .firstContact] {
            host.velocityChoice.selectItem(at: mode.rawValue)
            host.changeVelocity()
            host.handleButton(.fixedVel, down: true)
            host.handleButton(.fixedVel, down: false)
            XCTAssertEqual(host.velocityMode, .fixed)
            host.handleButton(.fixedVel, down: true)
            host.handleButton(.fixedVel, down: false)
            XCTAssertEqual(host.velocityMode, mode)
            XCTAssertEqual(host.velocityChoice.indexOfSelectedItem, mode.rawValue)
        }
        host.setPadResponse(PadResponse(sensitivity: .high, curve: .soft, aftertouch: false))
        XCTAssertEqual(host.padResponse.sensitivity, .high)
        XCTAssertEqual(host.padResponse.curve, .soft)
        XCTAssertFalse(host.padResponse.aftertouch)
        XCTAssertEqual(host.performance.currentResponse, host.padResponse)
    }

    func testKeysRoutingNoticeOverridesCachedDrumFeedbackAndClears() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "test"
        for notice in ["2 armed MK3 tracks", ""] {
            let payload: [String: Any] = [
                "selected": "Keys", "tempo": 120, "playing": false,
                "drums": ["target": "Old rack", "status": "Old warning", "pads": []] as [String: Any],
                "page": ["mode": "Keys", "generation": 1, "notes": Array(60..<76), "routingNotice": notice] as [String: Any]
            ]
            let bytes = try JSONSerialization.data(withJSONObject: payload)
            host.receiveSnapshot("test", state: try JSONDecoder().decode(LiveState.self, from: bytes))
            XCTAssertEqual(host.liveStatus.stringValue, notice)
            XCTAssertEqual(host.liveStatus.isHidden, notice.isEmpty)
            XCTAssertEqual(host.bank.notes, Array(60..<76))
        }
    }

    private func page(_ mode: String, _ generation: Int) throws -> ControlPage {
        let bytes = try JSONSerialization.data(withJSONObject: [
            "mode": mode, "generation": generation, "lights": Array(repeating: "empty", count: 16)
        ])
        return try JSONDecoder().decode(ControlPage.self, from: bytes)
    }

    func testHeldKnobAcrossPageAndTrackChanges() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        let controls = host.controls
        host.session = "test"
        controls.receive(try page("Mixer", 1))
        _ = controls.button(.knobTouch1, down: true)
        XCTAssertTrue(controls.allowsHardwareTurn(0))
        controls.select("Step")
        controls.receive(try page("Step", 2))
        XCTAssertFalse(controls.allowsHardwareTurn(0))
        _ = controls.button(.knobTouch1, down: false)
        _ = controls.button(.knobTouch1, down: true)
        XCTAssertTrue(controls.allowsHardwareTurn(0))
        controls.receive(try page("Drum", 3))
        XCTAssertFalse(controls.allowsHardwareTurn(0))
        _ = controls.button(.knobTouch1, down: false)
        _ = controls.button(.knobTouch1, down: true)
        host.gesture = "first track"
        XCTAssertTrue(controls.allowsHardwareTurn(0))
        host.gesture = nil  // Live invalidated the binding while the finger was down.
        XCTAssertFalse(controls.allowsHardwareTurn(0))
        _ = controls.button(.knobTouch1, down: false)
        XCTAssertTrue(controls.allowsHardwareTurn(0))
    }

    func testSessionLightsFollowPressReleaseAndMode() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "test"
        host.controls.receive(try page("Session", 1))
        let idle = host.ledFrame()
        XCTAssertEqual(idle.buttons[try XCTUnwrap(MK3Button.scene.whiteLEDAddr)-1], 63)
        XCTAssertEqual(idle.padsStrip[25], MK3LEDFrame.indexed(.white, .dimFlash))
        host.samplePad(0, pressure: 2048)
        XCTAssertEqual(host.ledFrame().padsStrip[25], MK3LEDFrame.indexed(.white, .flash))
        host.samplePad(0, pressure: 0)
        XCTAssertEqual(host.ledFrame(), idle)
    }

    func testMeterChangeOnlyRedrawsItsMixerPanel() throws {
        let json = #"{"mode":"Mixer","generation":7,"rows":[{"label":"A","value":"0"},{"label":"B","value":"0"},{"label":"C","value":"0"},{"label":"D","value":"0"},{"label":"E","value":"0"}]}"#
        var page = try JSONDecoder().decode(ControlPage.self, from: Data(json.utf8))
        XCTAssertFalse(page.applyMeters([1,2,3,4,5], generation: 6))
        XCTAssertTrue(page.applyMeters([1,2,3,4,5], generation: 7))
        let old = page
        XCTAssertTrue(page.applyMeters([1,2,3,4,7], generation: 7))
        XCTAssertTrue(PanelFace.controls(page, panel: 0).rendersSame(as: .controls(old, panel: 0)))
        XCTAssertFalse(PanelFace.controls(page, panel: 1).rendersSame(as: .controls(old, panel: 1)))
    }

    func testRapidAlternatingPadsIgnoreStaleLiveEchoesButFollowMouseClick() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "test"
        func receive(liveSelected: Int) throws {
            let pads: [[String: Any]] = (0..<16).map { i in
                ["note": 36 + i, "name": "Pad \(i + 1)", "occupied": true,
                 "selected": i == liveSelected, "muted": false, "solo": false, "color": 0xFF8800]
            }
            let payload: [String: Any] = [
                "selected": "Drums", "tempo": 120, "playing": false,
                "drums": ["target": "Drums", "status": "", "pads": pads] as [String: Any],
                "page": ["mode": "Drum", "generation": 1] as [String: Any]
            ]
            let bytes = try JSONSerialization.data(withJSONObject: payload)
            host.receiveSnapshot("test", state: try JSONDecoder().decode(LiveState.self, from: bytes))
        }
        func shownIndex() -> Int? {
            guard case let .drums(layout, sel, _) = host.liveFaces[0] else { return nil }
            return sel ?? layout.pads.firstIndex(where: \.selected)
        }

        // Start with Live selecting printed pad 0 (HID 12, note 36).
        try receive(liveSelected: 0)
        XCTAssertEqual(shownIndex(), 0)

        // Rapid alternating presses: HID 12 (printed 0, note 36) -> HID 13 (printed 1, note 37) -> HID 12 (printed 0, note 36).
        host.recordHardwarePadFocus(12)
        host.updateLiveFaces()
        XCTAssertEqual(shownIndex(), 0)
        host.recordHardwarePadFocus(13)
        host.updateLiveFaces()
        XCTAssertEqual(shownIndex(), 1)
        host.recordHardwarePadFocus(12)
        host.updateLiveFaces()
        XCTAssertEqual(shownIndex(), 0)

        // Live's delayed Auto-Select echo for pad 1 (note 37) arrives late — must NOT glitch back to pad 1!
        try receive(liveSelected: 1)
        XCTAssertEqual(shownIndex(), 0)

        // Live's final echo for pad 0 (note 36) arrives — stays smoothly on pad 0 and drains echoes.
        try receive(liveSelected: 0)
        XCTAssertEqual(shownIndex(), 0)

        // Now user clicks pad 5 in Live with the mouse — left display immediately follows!
        try receive(liveSelected: 5)
        XCTAssertEqual(shownIndex(), 5)
    }
}
