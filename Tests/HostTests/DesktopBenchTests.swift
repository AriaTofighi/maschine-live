import AppKit
import CoreMIDI
import PerformanceMIDI
import XCTest
@testable import MK3LiveHost

final class DesktopBenchTests: XCTestCase {
    func testTenDesktopHitsAndInputModeGates() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        let suite = "local.maschinelive.desktop-test.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Int.random(in: 1...Int(Int32.max)), forKey: "performanceUniqueID")
        let output = try PerformancePort(name: "MK3 Desktop Test", defaults: defaults)
        host.midi = output
        var endpoint = MIDIObjectRef()
        var type = MIDIObjectType.other
        XCTAssertEqual(MIDIObjectFindByUniqueID(output.uniqueID, &endpoint, &type), noErr)
        var client = MIDIClientRef()
        XCTAssertEqual(MIDIClientCreateWithBlock("Desktop receiver" as CFString, &client, nil), noErr)
        defer { MIDIClientDispose(client) }
        var port = MIDIPortRef()
        var words = [UInt32]()
        let lock = NSLock()
        let received = expectation(description: "ten complete strikes")
        received.expectedFulfillmentCount = 20
        XCTAssertEqual(MIDIInputPortCreateWithProtocol(client, "Receiver" as CFString, ._1_0, &port) { list, _ in
            for packet in list.unsafeSequence() {
                for word in packet.words() {
                    lock.withLock { words.append(word) }
                    received.fulfill()
                }
            }
        }, noErr)
        XCTAssertEqual(MIDIPortConnectSource(port, endpoint, nil), noErr)
        host.updateDesktopControls()
        XCTAssertTrue(host.liveButtons.allSatisfy { !$0.isEnabled })
        for _ in 0..<10 {
            XCTAssertTrue(host.hitButton.isEnabled)
            host.hitButton.performClick(nil)
            XCTAssertFalse(host.hitButton.isEnabled)
            RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        }
        wait(for: [received], timeout: 2)
        let pair: [UInt32] = [0x20902464, 0x20802400]
        XCTAssertEqual(lock.withLock { words }, Array(repeating: pair, count: 10).flatMap { $0 })
        XCTAssertTrue(host.bank.held.isEmpty)
        host.session = "test"
        host.generation = 1
        host.updateDesktopControls()
        XCTAssertTrue(host.liveButtons.allSatisfy(\.isEnabled))
        host.inputStarted = true
        host.updateDesktopControls()
        XCTAssertFalse(host.hitButton.isEnabled)
        XCTAssertTrue(host.liveButtons.allSatisfy { !$0.isEnabled })
    }
}
