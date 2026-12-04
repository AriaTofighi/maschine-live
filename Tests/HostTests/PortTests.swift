import XCTest
import CoreMIDI
import PerformanceMIDI
import PadKit

final class PortTests: XCTestCase {
    func testRealMIDIRoundTripAndStableEndpointID() throws {
        let suite = "local.maschinelive.test.\(UUID())"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let seed = Int32.random(in: 1...Int32.max)
        defaults.set(Int(seed), forKey: "performanceUniqueID")
        var output: PerformancePort? = try PerformancePort(name: "MK3 Test Output", defaults: defaults)
        let id = try XCTUnwrap(output?.uniqueID)
        var source = MIDIObjectRef()
        var type = MIDIObjectType.other
        XCTAssertEqual(MIDIObjectFindByUniqueID(id, &source, &type), noErr)
        var client = MIDIClientRef()
        XCTAssertEqual(MIDIClientCreateWithBlock("MK3 Test Receiver" as CFString, &client, nil), noErr)
        defer { MIDIClientDispose(client) }
        let received = expectation(description: "all 1000 note pairs")
        received.expectedFulfillmentCount = 2000
        let lock = NSLock()
        var actual = [UInt32]()
        var port = MIDIPortRef()
        XCTAssertEqual(MIDIInputPortCreateWithProtocol(client, "Receiver" as CFString, ._1_0, &port) { list, _ in
            list.unsafeSequence().forEach { packet in
                for word in packet.words() {
                    lock.withLock { actual.append(word) }
                    received.fulfill()
                }
            }
        }, noErr)
        XCTAssertEqual(MIDIPortConnectSource(port, source, nil), noErr)
        var bank = PadBank()
        var expected = [UInt32]()
        for i in 0..<1000 {
            for p in [1024, 0] {
                let bytes = try XCTUnwrap(bank.sample(i % 16, pressure: p))
                expected.append(0x20000000 | UInt32(bytes[0]) << 16 | UInt32(bytes[1]) << 8 | UInt32(bytes[2]))
                try output?.send(bytes)
            }
            if i % 16 == 0 { Thread.sleep(forTimeInterval: 0.002) }
        }
        wait(for: [received], timeout: 5)
        XCTAssertEqual(lock.withLock { actual }, expected)
        let other = try PerformancePort(name: "MK3 Test Collision", defaults: defaults)
        XCTAssertNotEqual(other.uniqueID, id)
        XCTAssertEqual(MIDIObjectFindByUniqueID(id, &source, &type), noErr)
        let newID = other.uniqueID
        withExtendedLifetime(other) { XCTAssertNotEqual(newID, 0) }
        output = nil
        defaults.set(Int(id), forKey: "performanceUniqueID")
        let reopened = try PerformancePort(name: "MK3 Reopened", defaults: defaults)
        XCTAssertEqual(reopened.uniqueID, id)
    }
}
