import XCTest
import ControlLink

final class BridgeTests: XCTestCase {
    func testTransportAgainstPythonRemoteScript() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let key = dir.appendingPathComponent("key")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bridge = try LiveBridge(keyURL: key)
        let ready = expectation(description: "listener")
        let stopped = expectation(description: "Live received play and stop")
        var port: UInt16 = 0
        bridge.onListening = { port = $0; ready.fulfill() }
        var states = [Bool]()
        bridge.onSnapshot = { msg in
            guard let playing = msg["playing"] as? Bool, let name = msg["selected"] as? String else { return }
            states.append(playing)
            if name == "Stopped from MK3" { stopped.fulfill() }
            else { bridge.transport(playing ? "transport.stop" : "transport.play", session: msg["session"] as? String) }
        }
        try bridge.start(port: 0)
        defer { bridge.stop() }
        wait(for: [ready], timeout: 3)
        let proc = Process()
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = ["-B", root.appendingPathComponent("Tests/virtual_live.py").path, key.path, String(port)]
        try proc.run()
        wait(for: [stopped], timeout: 6)
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0)
        XCTAssertEqual(states, [false, true, false])
    }
}
