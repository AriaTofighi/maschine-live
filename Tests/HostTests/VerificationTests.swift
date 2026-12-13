import XCTest
import AppKit
import MK3Kit
@testable import MK3LiveHost

final class VerificationTests: XCTestCase {
    let file = URL(fileURLWithPath: "/captures/example.tsv")
    let header = "uptime_ns\tkind\tindex\tvalue\tspan\n"

    func testHardwareEvidenceRequiresCompleteGestureInOneCapture() throws {
        var history = CaptureVerification()
        try history.include(header + "1\tbutton\t6\t1\t0\n2\tpad\t0\t0\t0", file: file)
        try history.include(header + "3\tbutton\t6\t0\t0", file: file)
        XCTAssertEqual(history.controls[.button(.shift)]?.complete, false)
        XCTAssertNil(history.controls[.pad(0)])
        try history.include(header + """
        4\tbutton\t6\t1\t0
        5\tbutton\t6\t0\t0
        6\tencoder\t0\t1\t0
        7\tencoder\t0\t-1\t0
        8\tstrip\t0\t5\t0
        9\tstrip\t0\t55\t0
        10\tstrip\t0\t-1\t0
        11\tknob\t0\t5\t1000
        """, file: file)
        for key: HardwareControl in [.button(.shift), .encoder, .strip] {
            XCTAssertEqual(history.controls[key]?.complete, true)
        }
        XCTAssertEqual(history.controls[.knob(0)]?.complete, false)
        XCTAssertThrowsError(try history.include(header + "malformed", file: file))
    }

    func testMidiNeedsBothMatchedEdgesOrAttributedRemappedNote() throws {
        var history = CaptureVerification()
        try history.include(header + """
        1\tpad\t12\t400\t0
        2\tmidiSent\t36\t100\t144
        3\tpad\t12\t0\t0
        4\tmidiSent\t36\t0\t128
        5\tpad\t13\t300\t0
        6\tpad\t13\t0\t0
        7\tmidiSent\t37\t0\t128
        8\tpadMidiSent\t14\t64\t144
        9\tpadMidiSent\t14\t64\t128
        """, file: file)
        XCTAssertEqual(history.controls[.pad(12)]?.note, 36)
        XCTAssertEqual(history.controls[.pad(12)]?.attributed, false)
        XCTAssertNil(history.controls[.pad(13)]?.note)
        XCTAssertEqual(history.controls[.pad(14)]?.note, 64)
        XCTAssertEqual(history.controls[.pad(14)]?.attributed, true)
    }

    func testLiveEvidencePersistsAndKeepsPageAndSourceDistinct() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("verified-live.json")
        let log = LiveVerificationLog(file: url)
        let updated = expectation(description: "initial load and three distinct checks")
        updated.expectedFulfillmentCount = 4
        var counts = [Int]()
        log.onUpdate = { result in
            XCTAssertTrue(Thread.isMainThread)
            counts.append((try? result.get().count) ?? -1)
            updated.fulfill()
        }
        log.record(control: "button.play", page: "Drum", action: "transport.play")
        log.record(control: "button.play", page: "Drum", action: "transport.play")
        log.record(control: "button.play", page: "Mixer", action: "transport.play")
        log.record(control: "button.play", page: "Mixer", action: "Started playback", observed: true)
        log.finishAndWait()
        wait(for: [updated], timeout: 2)
        XCTAssertEqual(counts, [0, 1, 2, 3])
        let checks = try JSONDecoder().decode([LiveCheck].self, from: Data(contentsOf: url))
        XCTAssertEqual(checks.map(\.page), ["Drum", "Mixer", "Mixer"])
        XCTAssertEqual(checks.map(\.observed), [false, false, true])
    }

    func testUnreadableVerificationHistoryIsNeverOverwritten() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        let original = Data("broken".utf8)
        try original.write(to: url)
        let log = LiveVerificationLog(file: url)
        log.record(control: "button.play", page: "Drum", action: "transport.play")
        log.finishAndWait()
        XCTAssertEqual(try Data(contentsOf: url), original)
    }

    func testOnlySuccessfulHardwareRepliesConfirmLive() {
        let origin = ["control": "button.mixer", "page": "Drum"]
        var reply: [String: Any] = ["ok": true, "action": "page.mode", "mode": "Mixer"]
        XCTAssertNil(LiveCheck.acknowledged(reply))
        reply["hardware"] = origin
        XCTAssertEqual(LiveCheck.acknowledged(reply)?.action, "page.mode → Mixer")
        reply["ok"] = false
        XCTAssertNil(LiveCheck.acknowledged(reply))
        reply["ok"] = true
        reply["action"] = "page.release"
        XCTAssertNil(LiveCheck.acknowledged(reply))
    }

    func testDiagramContainsEveryPhysicalInputOnce() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        let panel = DeviceSurface(host: host)
        panel.checking = true
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(panel.view)
        let switches = views.compactMap { $0 as? NSButton }.filter { $0.target === panel && $0.identifier != nil && $0.toolTip != nil }
        XCTAssertEqual(switches.count, MK3Button.allCases.count + 16 + 8 + 2)
        XCTAssertEqual(switches.first { $0.toolTip == "Pad 1" }?.title, "1")
        let pad13 = try XCTUnwrap(switches.first { $0.toolTip == "Pad 13" })
        let pad1 = try XCTUnwrap(switches.first { $0.toolTip == "Pad 1" })
        XCTAssertEqual(pad1.frame.minX, pad13.frame.minX)
        XCTAssertGreaterThan(pad1.frame.minY, pad13.frame.minY)

        try XCTUnwrap(switches.first { $0.toolTip == "Mute" }).performClick(nil)
        let guide = try XCTUnwrap(views.compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "gestureInstructions" })
        let capture = panel.capture
        XCTAssertEqual(capture.title, "Start Capture")
        XCTAssertFalse(capture.isEnabled)
        XCTAssertTrue(guide.stringValue.contains("MK3 input"))
        host.inputStarted = true
        host.mk3Connected = true
        panel.updateCaptureGuidance()
        XCTAssertTrue(capture.isEnabled)
        XCTAssertTrue(guide.stringValue.contains("Press and release Mute on the MK3"))
        XCTAssertGreaterThan(guide.fittingSize.height, 0)
    }

    func testGuidedCaptureSkipsSavedAndOutOfOrderGesturesAndResumes() throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let host = MK3LiveHost.Host()
        host.inputTrace = InputTrace(directory: directory) { [weak host] result in
            DispatchQueue.main.async {
                switch result {
                case .success(let file): host?.device.readCaptures(afterSaving: file)
                case .failure(let error): XCTFail(error.localizedDescription)
                }
            }
        }
        host.inputStarted = true
        host.mk3Connected = true
        let panel = host.device
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(panel.view)
        let instruction = try XCTUnwrap(views.compactMap { $0 as? NSTextField }.first {
            $0.identifier?.rawValue == "gestureInstructions"
        })

        let unchecked: Set<MK3Button> = [.plugin, .arranger, .mixer]
        var saved = [InputTrace.Sample]()
        func gesture(_ kind: InputTrace.Kind, _ index: Int, _ values: [Int]) {
            for value in values {
                saved.append(.init(time: UInt64(saved.count), kind: kind, index: index, value: value, span: 0))
            }
        }
        for button in MK3Button.allCases where !unchecked.contains(button) { gesture(.button, button.rawValue, [1, 0]) }
        for pad in 0..<16 { gesture(.pad, pad, [400, 0]) }
        for knob in 0..<11 { gesture(.knob, knob, [1, -1]) }
        gesture(.encoder, 0, [-1, 1])
        gesture(.strip, 0, [20, 40, -1])
        try InputTrace.write(saved, to: directory.appendingPathComponent("prior.tsv"))

        func waitUntil(_ condition: () -> Bool, line: UInt = #line) {
            let deadline = Date().addingTimeInterval(3)
            while !condition() && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
            XCTAssertTrue(condition(), line: line)
        }
        let trace = host.inputTrace
        panel.checking = true
        panel.capture.performClick(nil)
        waitUntil { instruction.stringValue.contains("Plug-in") }
        trace.record(.button, MK3Button.arranger.rawValue, 1)
        trace.record(.button, MK3Button.arranger.rawValue, 0)
        trace.record(.button, MK3Button.plugin.rawValue, 1)
        panel.pollGuide()
        XCTAssertTrue(instruction.stringValue.contains("Plug-in"), "A press still needs its release")
        trace.record(.button, MK3Button.plugin.rawValue, 0)
        panel.pollGuide()
        XCTAssertTrue(instruction.stringValue.contains("Mixer"), "Arranger was already pressed out of order")

        panel.capture.performClick(nil)
        waitUntil { !trace.isActive && panel.capture.isEnabled }
        panel.capture.performClick(nil)
        XCTAssertTrue(instruction.stringValue.contains("Mixer"))
        trace.record(.button, MK3Button.mixer.rawValue, 1)
        for _ in 1..<32768 { trace.record(.frameQueued, 0, 1) }
        XCTAssertTrue(trace.counts.full)
        waitUntil { trace.isActive }
        trace.record(.button, MK3Button.mixer.rawValue, 0)
        panel.pollGuide()
        XCTAssertTrue(trace.isActive, "Two partial gestures across a file boundary cannot verify Mixer")
        trace.record(.button, MK3Button.mixer.rawValue, 1)
        trace.record(.button, MK3Button.mixer.rawValue, 0)
        panel.pollGuide()
        XCTAssertFalse(trace.isActive)
        waitUntil { instruction.stringValue == "All hardware inputs verified." }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path).count, 4)
    }

    func testFaceplateMenuSwitchingAndTakeover() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "test"
        let device = host.device
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let keys = descendants(device.view).compactMap { $0 as? HardwareKey }
        let pattern = try XCTUnwrap(keys.first { $0.control == .button(.pattern) })
        let events = try XCTUnwrap(keys.first { $0.control == .button(.events) })
        var now: UInt64 = 0
        host.controls.clock = { now }
        var sent = [String]()
        host.controls.onCommand = { action, _ in sent.append(action) }
        func click(_ key: HardwareKey, hold: Bool = false) {
            device.began(key)
            now += hold ? PageControls.menuTapThresholdNS : 50_000_000
            device.ended(key)
        }

        click(pattern, hold: true)
        XCTAssertTrue(pattern.pressed && host.controls.patternHeld)
        click(events, hold: true)
        XCTAssertFalse(pattern.pressed)
        XCTAssertFalse(host.controls.patternHeld)
        XCTAssertTrue(events.pressed && host.controls.eventsHeld)
        click(events)
        XCTAssertFalse(events.pressed)
        XCTAssertFalse(host.controls.eventsHeld)
        XCTAssertTrue(sent.isEmpty)

        click(pattern, hold: true)
        host.controls.reset()
        XCTAssertFalse(pattern.pressed)
        XCTAssertFalse(host.controls.patternHeld)
        click(pattern)
        XCTAssertEqual(sent, ["clip.create"])

        click(events, hold: true)
        for down in [true, false] {
            device.press(.button(.events), down: down)
            host.handleButton(.events, down: down)
            now += PageControls.menuTapThresholdNS
        }
        XCTAssertFalse(events.pressed)
        XCTAssertFalse(host.controls.eventsHeld)
        click(events)
        XCTAssertEqual(sent, ["clip.create", "page.mode"])
    }

    func testFaceplateLatchesModifiersAndMirrorsLights() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        let device = host.device
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let keys = descendants(device.view).compactMap { $0 as? HardwareKey }
        let shift = try XCTUnwrap(keys.first { $0.toolTip == "Shift" })
        XCTAssertTrue(device.performing)
        device.began(shift); device.ended(shift)
        XCTAssertTrue(host.shiftHeld)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(shift.light, .on)
        XCTAssertEqual(shift.bloom, 1, accuracy: 0.01)
        device.began(shift); device.ended(shift)
        XCTAssertFalse(host.shiftHeld)

        let padMode = try XCTUnwrap(keys.first { $0.toolTip == "Pad Mode" })
        XCTAssertEqual(padMode.light, .on, "The current page's button is lit, as on the hardware")
        device.checking = true
        XCTAssertFalse(device.performing)
        withExtendedLifetime(host) {}
    }

    func testSupersededResizeDeadlineCannotUndoAJump() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: .borderless, backing: .buffered, defer: false)
        let expanded = Morph.State(frame: window.frame, reveal: 1, inspector: 0)
        let collapsed = Morph.State(frame: window.frame, reveal: 0, inspector: 0)
        var reveals = [CGFloat]()
        var completions = [String]()
        let morph = Morph(window: window, duration: 0.02) { reveals.append($0.reveal) }
        morph.run(from: expanded, to: collapsed) { completions.append("old") }
        let wasAnimating = morph.isRunning
        morph.jump(to: expanded) { completions.append("new") }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        XCTAssertEqual(completions, wasAnimating ? ["new"] : ["old", "new"])
        XCTAssertEqual(reveals.last, 1)
        XCTAssertFalse(morph.isRunning)
    }

    func testCollapseAndCheckModeResizeTheWindow() {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.buildInterface()
        if host.collapsed { host.toggleCollapsed() }
        func settle() {
            let deadline = Date().addingTimeInterval(2)
            while host.device.morph?.isRunning == true && Date() < deadline {
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
            }
        }
        settle()
        let expanded = host.window.frame
        host.toggleCollapsed()
        settle()
        XCTAssertTrue(host.device.stage.collapsed)
        XCTAssertEqual(host.device.stage.reveal, 0)
        XCTAssertLessThan(host.window.frame.height, expanded.height)
        host.toggleChecking()
        settle()
        XCTAssertFalse(host.collapsed, "Checking controls shows the whole controller")
        XCTAssertEqual(host.device.inspectorReveal, 1)
        XCTAssertTrue(host.device.checking)
        XCTAssertTrue(host.controls.chooser.isHidden)
        XCTAssertFalse(host.device.capture.isHidden)
        host.toggleChecking()
        settle()
        XCTAssertFalse(host.device.checking)
        XCTAssertEqual(host.window.frame.width, expanded.width, accuracy: 1)
        UserDefaults.standard.removeObject(forKey: Host.collapsedKey)
    }
}
