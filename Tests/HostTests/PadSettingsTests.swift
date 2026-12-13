import AppKit
import ControlLink
import MK3Kit
import PadKit
import PanelKit
import XCTest
@testable import MK3LiveHost

final class PadSettingsTests: XCTestCase {
    func testAllVelocityLevelsRetriggerAndReleaseOnPrivateMIDI() throws {
        try OfflinePadBench().verifyVelocityLevels()
    }

    func testSettingsKnobsAndEarlyModifierRelease() {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.handleButton(.settings, down: true)
        host.handleButton(.knobTouch1, down: true)
        host.turnKnob(0, delta: 10, span: 127)
        host.turnKnob(1, delta: -8, span: 127)
        XCTAssertEqual(host.padResponse.sensitivity.rawValue, 60)
        XCTAssertEqual(host.padResponse.curve, .soft1)
        host.handleButton(.settings, down: false)
        host.turnKnob(0, delta: 10, span: 127)
        host.handleButton(.knobTouch1, down: false)
        XCTAssertTrue(host.controls.touched.isEmpty)
        XCTAssertNil(host.gesture)
        XCTAssertEqual(host.padResponse.sensitivity.rawValue, 60)
    }

    func testFixedAdjustmentDoesNotToggleOnPressOrRelease() {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.selectVelocity(.fixed)
        host.handleButton(.fixedVel, down: true)
        XCTAssertEqual(host.velocityMode, .fixed)
        host.controls.axis(-3)
        host.handleButton(.fixedVel, down: false)
        XCTAssertEqual(host.velocityMode, .fixed)
        XCTAssertEqual(host.padResponse.fixedVelocity, 97)
        host.handleButton(.fixedVel, down: true)
        XCTAssertEqual(host.velocityMode, .fixed)
        host.handleButton(.fixedVel, down: false)
        XCTAssertEqual(host.velocityMode, .defaultMode)
    }

    func testSettingsOnlyRecallsWindowOnUnmodifiedTap() {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                               styleMask: .titled, backing: .buffered, defer: false)
        defer { host.window.orderOut(nil); host.padSettings?.window.orderOut(nil) }
        host.handleButton(.settings, down: true)
        XCTAssertFalse(host.window.isVisible)
        host.turnKnob(1, delta: 1, span: 127)
        host.handleButton(.settings, down: false)
        XCTAssertFalse(host.window.isVisible)
        host.shiftHeld = true
        host.controls.legend = []
        host.handleButton(.settings, down: true)
        XCTAssertNil(host.controls.legend)
        host.shiftHeld = false
        host.handleButton(.settings, down: false)
        XCTAssertFalse(host.window.isVisible)
        host.handleButton(.settings, down: true)
        host.handleButton(.settings, down: false)
        XCTAssertTrue(host.window.isVisible)
    }

    func testTimingChoiceWorksWithoutMainPopup() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        let settings = PadSettings(host: host)
        defer { settings.window.close() }
        let content = try XCTUnwrap(settings.window.contentView)
        func timingMenu(_ view: NSView) -> NSPopUpButton? {
            if let menu = view as? NSPopUpButton, menu.itemTitles == VelocityMode.allCases.map(\.title) { return menu }
            return view.subviews.lazy.compactMap(timingMenu).first
        }
        let menu = try XCTUnwrap(timingMenu(content))
        menu.selectItem(at: VelocityMode.peak2ms.rawValue)
        XCTAssertTrue(menu.sendAction(menu.action, to: menu.target))
        XCTAssertEqual(host.velocityMode, .peak2ms)
    }

    func testFirmwareOnsetSurvivesLowPressureRiseButExpires() throws {
        for sensitivity in [0, 25] {
            for gap in [2, 9] {
                let pads = PerformancePads()
                var now: UInt64 = 1_000_000_000
                pads.clock = { now }
                pads.setVelocity(.firstContact)
                let setting = try XCTUnwrap(PadSensitivity(rawValue: sensitivity))
                pads.setResponse(PadResponse(sensitivity: setting))
                pads.sample(13, pressure: 85, flags: 1, hardware: true)
                now += 1_000_000
                pads.sample(13, pressure: 150, flags: 4, hardware: true)
                now += UInt64(gap) * 1_000_000
                pads.sample(12, pressure: 2200, flags: 1, hardware: true)
                pads.sample(13, pressure: 330, flags: 4, hardware: true)
                XCTAssertEqual(pads.snapshot.held.contains(13), gap == 2)
            }
        }
    }

    func testScalingAndSensitivity() {
        XCTAssertEqual(VelocityCurve.allCases.count, 7)
        let levels = VelocityCurve.allCases.map { $0.map(0.5) }
        XCTAssertEqual(levels, levels.sorted(by: >))
        XCTAssertEqual(Set(levels).count, 7)
        let sensitivity = PadSensitivity.allCases
        XCTAssertEqual(sensitivity.count, 101)
        XCTAssertEqual(sensitivity.map(\.press), sensitivity.map(\.press).sorted(by: >))
        for setting in sensitivity {
            XCTAssertLessThan(setting.release, setting.press)
            XCTAssertLessThan(setting.press, setting.ceiling)
        }
        XCTAssertEqual(PadResponse.default.pressThreshold(for: 0), 120)
        XCTAssertEqual(PadResponse.default.releaseThreshold(for: 0), 75)
    }

    func testSettingsPersistResetAndRestoreLastDynamicMode() throws {
        _ = NSApplication.shared
        let domain = "local.mk3live.pads.test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let first = MK3LiveHost.Host()
        first.restorePadSettings(defaults)
        first.selectVelocity(.peak2ms)
        let response = PadResponse(sensitivity: try XCTUnwrap(PadSensitivity(rawValue: 81)), curve: .hard3, aftertouch: false)
        first.setPadResponse(response)
        first.handleButton(.fixedVel, down: true)
        first.controls.axis(-21)
        first.handleButton(.fixedVel, down: false)
        let restored = MK3LiveHost.Host()
        restored.restorePadSettings(defaults)
        XCTAssertEqual(restored.velocityMode, .fixed)
        XCTAssertEqual(restored.padResponse.fixedVelocity, 79)
        XCTAssertEqual(restored.padResponse.curve, .hard3)
        XCTAssertEqual(restored.padResponse.sensitivity.rawValue, 81)
        XCTAssertFalse(restored.padResponse.aftertouch)
        XCTAssertEqual(restored.performance.currentResponse, restored.padResponse)
        XCTAssertEqual(restored.velocityMode.velocity(peak: 3200, response: restored.padResponse), 79)
        restored.handleButton(.fixedVel, down: true)
        restored.handleButton(.fixedVel, down: false)
        XCTAssertEqual(restored.velocityMode, .peak2ms)
        let settings = PadSettings(host: restored)
        XCTAssertGreaterThan(settings.window.frame.height, 170)
        settings.window.close()
        restored.resetPadSettings()
        XCTAssertEqual(PadPreferences.read(defaults).response, .default)
        XCTAssertEqual(PadPreferences.read(defaults).mode, .defaultMode)
    }

    func testShiftLevelsFocusDisplayAndModeExit() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "test"
        func receive(_ mode: String) throws {
            let pads: [[String: Any]] = (0..<16).map { i in
                ["note": 36 + i, "name": "Sound", "occupied": true, "selected": i == 5,
                 "muted": false, "solo": false, "color": 0xFF8800]
            }
            let payload: [String: Any] = [
                "selected": "Kit", "tempo": 120, "playing": false, "padMode": mode,
                "drums": ["target": "Kit", "status": "", "pads": pads] as [String: Any],
                "page": ["mode": mode, "generation": 1] as [String: Any]
            ]
            let bytes = try JSONSerialization.data(withJSONObject: payload)
            host.receiveSnapshot("test", state: try JSONDecoder().decode(LiveState.self, from: bytes))
        }
        try receive("Drum")
        host.shiftHeld = true
        host.handleButton(.fixedVel, down: true)
        host.handleButton(.fixedVel, down: false)
        host.shiftHeld = false
        XCTAssertEqual(host.levelNote, 41)
        XCTAssertEqual(host.velocityMode, .peak4ms)
        guard case .velocities(41, _, _, _) = host.liveFaces[1] else { return XCTFail("Missing velocity grid") }
        let normal = MK3DisplayProtocol.rgb565(from: host.liveFaces[1].render())
        host.samplePad(3, pressure: 400)
        host.updateLiveFaces()
        XCTAssertEqual(host.bank.soundingPitches(for: 3), [41])
        XCTAssertNotEqual(normal, MK3DisplayProtocol.rgb565(from: host.liveFaces[1].render()))
        host.samplePad(3, pressure: 0)
        try receive("Keys")
        XCTAssertNil(host.levelNote)
        host.toggleLevels()
        XCTAssertNil(host.levelNote)
    }

    func testFirmwareHitsPreserveQuietNeighborInEitherOrder() {
        for order in [[12, 13], [13, 12]] {
            let pads = PerformancePads()
            var now: UInt64 = 1_000_000_000
            pads.clock = { now }
            for i in order {
                let peak = i == 12 ? 2200 : 300
                pads.sample(i, pressure: 85, flags: 1, hardware: true)
                pads.sample(i, pressure: 120, flags: 4, hardware: true)
                pads.sample(i, pressure: peak, flags: 4, hardware: true)
                pads.sample(i, pressure: peak - 40, flags: 4, hardware: true)
                now += 1_000_000
            }
            XCTAssertEqual(pads.snapshot.held, [12, 13])
            for i in order { pads.sample(i, pressure: 0, flags: 2, hardware: true) }
            XCTAssertFalse(pads.busy)
        }
    }

    func testQuietRetriggerNeedsFreshEdgeDuringRebound() {
        for (gap, flag, accepted) in [(12, 1, false), (20, 1, true), (30, 1, true), (40, 4, false), (60, 4, true)] {
            let pads = PerformancePads()
            var now: UInt64 = 1_000_000_000
            pads.clock = { now }
            var edges = [Bool]()
            pads.onEdge = { _, down in edges.append(down) }
            pads.sample(12, pressure: 2200, flags: 1, hardware: true)
            pads.sample(12, pressure: 0, flags: 2, hardware: true)
            now += UInt64(gap) * 1_000_000
            pads.sample(12, pressure: 300, flags: flag, hardware: true)
            pads.sample(12, pressure: 0, flags: 2, hardware: true)
            XCTAssertEqual(edges, accepted ? [true, false, true, false] : [true, false], "Gap \(gap)")
        }
    }
}
