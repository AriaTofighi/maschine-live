import Foundation
import XCTest
@testable import PigmentsKit

final class IdentityTests: XCTestCase {
    func testIdIsTwelveHexOfSHA256() {
        // sha256("abc") = ba7816bf8f01cfea...
        XCTAssertEqual(PigmentsID.make(archive: Data("abc".utf8)), "ba7816bf8f01")
        XCTAssertEqual(PigmentsID.make(archive: Data()).count, 12)
        XCTAssertNotEqual(PigmentsID.make(archive: Data("abd".utf8)), "ba7816bf8f01")
    }

    func testParseChainName() {
        XCTAssertEqual(PigmentsID.parse(chainName: "Pigments · 3fa2c19e0b4d"), "3fa2c19e0b4d")
        XCTAssertEqual(PigmentsID.parse(chainName: PigmentsID.chainName(id: "0123456789ab")), "0123456789ab")
        XCTAssertEqual(PigmentsID.parse(chainName: "Pigments · 3FA2C19E0B4D"), "3fa2c19e0b4d")
        XCTAssertNil(PigmentsID.parse(chainName: "Pigments"))
        XCTAssertNil(PigmentsID.parse(chainName: "Pigments · 3fa2c19e0b4"), "11 digits")
        XCTAssertNil(PigmentsID.parse(chainName: "Pigments · 3fa2c19e0b4dd"), "13 digits is not an id")
        XCTAssertNil(PigmentsID.parse(chainName: "Pigments · 3fa2c19e0b4g"))
        XCTAssertNil(PigmentsID.parse(chainName: ""))
        XCTAssertEqual(PigmentsID.parse(chainName: "abcdefabcdef"), "abcdefabcdef")
    }

    func testStateStoreSaveLoad() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pigments-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = PigmentsStateStore(directory: dir)
        let data = try Fixtures.data("small-7.0.state")
        let id = store.save(data)
        XCTAssertEqual(id, PigmentsID.make(archive: data))
        XCTAssertEqual(store.save(data), id, "saving twice is harmless")
        XCTAssertEqual(store.load(id: id), data)
        XCTAssertTrue(store.has(id: id))
        XCTAssertNil(store.load(id: "000000000000"))
        // A damaged file is not served under the id.
        try Data("broken".utf8).write(to: dir.appendingPathComponent("\(id).state"))
        XCTAssertNil(store.load(id: id))
    }

    func testStateStoreFallsBackToFactoryPresets() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pigments-store-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let nks = dir.appendingPathComponent("Test.nksf")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let state = try Fixtures.data("small-0.9.state")
        try Fixtures.nksf(state: state).write(to: nks)
        let id = PigmentsID.make(archive: state)
        let store = PigmentsStateStore(directory: dir.appendingPathComponent("states"))
        store.nksResolver = { $0 == id ? nks : nil }
        XCTAssertEqual(store.load(id: id), state)
        XCTAssertNil(store.load(id: "ffffffffffff"))
    }

    func testGzipRoundTrip() throws {
        var generator = SystemRandomNumberGenerator()
        for size in [0, 1, 7, 1000, 70_000, 400_000] {
            var bytes = [UInt8]()
            for i in 0..<size { bytes.append(i % 5 == 0 ? UInt8.random(in: 0...255, using: &generator) : UInt8(i % 17)) }
            let data = Data(bytes)
            XCTAssertEqual(try Gzip.decompress(Gzip.compress(data)), data, "size \(size)")
        }
        XCTAssertThrowsError(try Gzip.decompress(Data("not gzip at all, really".utf8)))
    }

    func testGunzipReadsSystemGzipOutput() throws {
        let text = Data(String(repeating: "Pigments ", count: 5000).utf8)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        p.arguments = ["-c", "-9"]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        try p.run()
        input.fileHandleForWriting.write(text)
        try input.fileHandleForWriting.close()
        let gz = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(try Gzip.decompress(gz), text)
    }
}
