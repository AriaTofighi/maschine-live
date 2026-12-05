import AppKit
import XCTest
@testable import MK3LiveHost
@testable import ControlLink

final class BridgeTests: XCTestCase {
    func testRelativeTurnsPreserveReversalsTouchAndTarget() {
        let step: LiveBridge.Message = ["action":"page.nudge", "generation":7, "index":2, "gesture":"a", "fine":false, "delta":1]
        XCTAssertEqual(LiveBridge.combined(step, step)?["delta"] as? Int, 2)
        for (key,value) in [("delta", -1 as Any), ("index", 3), ("gesture", "b"), ("fine", true), ("generation", 8)] {
            var next = step
            next[key] = value
            XCTAssertNil(LiveBridge.combined(step, next))
        }
    }

    func testTransportAgainstPythonRemoteScript() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let key = dir.appendingPathComponent("key")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bridge = try LiveBridge(keyURL: key)
        let ready = expectation(description: "listener")
        let stopped = expectation(description: "Live received play and stop")
        var port: UInt16 = 0
        bridge.onListening = { port = $0; ready.fulfill() }
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.bridge = bridge
        var states = [Bool]()
        var volumes = [String]()
        let actions = ["Play", "Volume +", "Volume −", "Stop"]
        var decodedCount = 0
        let playReply = expectation(description: "physical play command acknowledged with its origin")
        bridge.onTiming = { trace in
            if trace["action"] as? String == "transport.play" {
                XCTAssertEqual(LiveCheck.acknowledged(trace)?.control, "button.play")
                playReply.fulfill()
            } else { XCTAssertNil(LiveCheck.acknowledged(trace)) }
        }
        bridge.onDecodedSnapshot = { _, _, page in
            XCTAssertEqual(page?.mode, "Drum")
            decodedCount += 1
        }
        bridge.onSnapshot = { msg in
            guard let playing = msg["playing"] as? Bool, let name = msg["selected"] as? String else { return }
            states.append(playing)
            if name == "Stopped from MK3" { stopped.fulfill() }
            else {
                host.session = msg["session"] as? String
                host.generation = msg["generation"] as? Int ?? 0
                host.updateDesktopControls()
                let index = volumes.count
                guard index < actions.count else { return XCTFail("Unexpected snapshot") }
                guard let button = host.liveButtons.first(where: { $0.title == actions[index] }) else { return XCTFail("Missing desktop control") }
                volumes.append(msg["volume"] as? String ?? "")
                XCTAssertTrue(button.isEnabled)
                if actions[index] == "Play" {
                    LiveBridge.$hardwareOrigin.withValue(["control": "button.play", "page": "Drum"]) { button.performClick(nil) }
                } else { button.performClick(nil) }
            }
        }
        try bridge.start(port: 0)
        defer { bridge.stop() }
        wait(for: [ready], timeout: 3)
        let proc = Process()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-B", root.appendingPathComponent("Tests/virtual_live.py").path, key.path, String(port), "--slow-command"]
        try proc.run()
        wait(for: [stopped, playReply], timeout: 9)
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
        XCTAssertEqual(decodedCount, states.count)
        XCTAssertEqual(states, [false, true, true, true, false])
        XCTAssertEqual(volumes, ["0.5000", "0.5000", "0.5079", "0.5000"])
    }
}
