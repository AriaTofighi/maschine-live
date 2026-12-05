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
        XCTAssertTrue(try log.record(control: "button.play", page: "Drum", action: "transport.play"))
        XCTAssertFalse(try log.record(control: "button.play", page: "Drum", action: "transport.play"))
        XCTAssertTrue(try log.record(control: "button.play", page: "Mixer", action: "transport.play"))
        XCTAssertTrue(try log.record(control: "button.play", page: "Mixer", action: "Started playback", observed: true))
        XCTAssertEqual(LiveVerificationLog(file: url).checks, log.checks)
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
        let panel = VerificationWindow(host: host)
        panel.refresh()
        func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
        let views = descendants(try XCTUnwrap(panel.window.contentView))
        let switches = views.compactMap { $0 as? NSButton }.filter { $0.target === panel && $0.identifier != nil && $0.toolTip != nil }
        XCTAssertEqual(switches.count, MK3Button.allCases.count + 16 + 11 + 2)
        XCTAssertEqual(switches.first { $0.toolTip == "Pad 1" }?.title, "1")
        let pad13 = try XCTUnwrap(switches.first { $0.toolTip == "Pad 13" })
        let pad1 = try XCTUnwrap(switches.first { $0.toolTip == "Pad 1" })
        XCTAssertEqual(pad1.frame.minX, pad13.frame.minX)
        XCTAssertGreaterThan(pad1.frame.minY, pad13.frame.minY)

        try XCTUnwrap(switches.first { $0.toolTip == "Mute" }).performClick(nil)
        let guide = try XCTUnwrap(views.compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "gestureInstructions" })
        let capture = try XCTUnwrap(views.compactMap { $0 as? NSButton }.first { $0.title == "Start Capture" })
        XCTAssertFalse(capture.isEnabled)
        XCTAssertTrue(guide.stringValue.contains("MK3 input"))
        host.inputStarted = true
        host.mk3Connected = true
        panel.updateCaptureGuidance()
        XCTAssertTrue(capture.isEnabled)
        XCTAssertTrue(guide.stringValue.contains("Press and release Mute on the MK3"))
        XCTAssertGreaterThan(guide.fittingSize.height, 0)
    }
}
