import Foundation
import XCTest
@testable import PigmentsKit

enum Fixtures {
    static let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures")
    static let nksDirectory = URL(fileURLWithPath: "/Library/Arturia/Pigments/Third Party/Native Instruments/presets")

    static func data(_ name: String) throws -> Data { try Data(contentsOf: directory.appendingPathComponent(name)) }
    static func catalog() throws -> PigmentsCatalog { try PigmentsCatalog(url: directory.appendingPathComponent("catalog.json")) }
    static func archive(_ name: String) throws -> PigmentsArchive { try PigmentsArchive(data: data(name)) }
    static func structure(_ name: String = "small-7.0.state") throws -> PigmentsStructure {
        try PigmentsStructure(archive: archive(name), catalog: catalog())
    }
    static var nksFiles: [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: nksDirectory, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension == "nksf" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// A minimal NKSF: RIFF NIKS, a MessagePack NISI chunk, and a PCHK chunk holding the same state twice.
    static func nksf(state: Data, name: String = "Test Preset") -> Data {
        func le32(_ v: Int) -> [UInt8] { (0..<4).map { UInt8((v >> (8 * $0)) & 0xFF) } }
        func chunk(_ id: String, _ payload: [UInt8]) -> [UInt8] {
            Array(id.utf8) + le32(payload.count) + payload + (payload.count % 2 == 1 ? [0] : [])
        }
        let nameBytes = Array(name.utf8)
        // {"name": name, "types": [["Bass", "Analog"]], "author": "Me"}
        var pack: [UInt8] = [0x83]
        pack += [0xA4] + Array("name".utf8) + [0xA0 | UInt8(nameBytes.count)] + nameBytes
        pack += [0xA5] + Array("types".utf8) + [0x91, 0x92, 0xA4] + Array("Bass".utf8) + [0xA6] + Array("Analog".utf8)
        pack += [0xA6] + Array("author".utf8) + [0xA2] + Array("Me".utf8)
        let nisi = le32(1) + pack
        let s = [UInt8](state)
        let pchk = le32(1) + le32(s.count) + le32(0) + le32(s.count) + le32(0) + s + s
        let body = Array("NIKS".utf8) + chunk("NISI", nisi) + chunk("PCHK", pchk)
        return Data(Array("RIFF".utf8) + le32(body.count) + body)
    }
}
