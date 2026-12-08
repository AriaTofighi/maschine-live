import Foundation
import XCTest
@testable import PigmentsKit

final class ArchiveTests: XCTestCase {
    func testFixturesRoundTripByteIdentical() throws {
        for name in ["small-7.0.state", "small-0.9.state"] {
            let data = try Fixtures.data(name)
            let archive = try PigmentsArchive(data: data)
            XCTAssertEqual(archive.serialized(), data, name)
        }
    }

    func testFixtureShape() throws {
        let a = try Fixtures.archive("small-7.0.state")
        XCTAssertEqual(a.floatCount, 85)
        XCTAssertEqual(a.blobCount, 15)
        XCTAssertEqual(a.version, "7.0.1.6772")
        XCTAssertEqual(try Fixtures.archive("small-0.9.state").version, "0.9.3.458")
        XCTAssertEqual(a.double("Engine2_ModuleType"), 0.5)
        XCTAssertEqual(a.value("Engine2_ModuleType"), "0.5")
        // Binary blobs survive: NULs, floats, nested archive, XML.
        let function = try XCTUnwrap(a.blob("Function1_Data"))
        XCTAssertEqual(function.count, 868)
        XCTAssertTrue(function.contains(0))
        XCTAssertTrue(try XCTUnwrap(a.value("__STATE__RESERVED__MIDICONFIG")).hasPrefix("<?xml"))
        XCTAssertEqual(try XCTUnwrap(a.blob("Engine1_AudioSampleObject")).count, 290)
        XCTAssertEqual(try XCTUnwrap(a.blob("Macro2_Name")).count, 16)
        XCTAssertNil(a.value("Nope"))
    }

    func testStagedPatchUpdatesLiveValuesBlobsAndRoutesTogether() throws {
        let catalog = try Fixtures.catalog()
        let base = try Fixtures.archive("small-7.0.state")
        var edits = PigmentsStagedEdits()
        edits.samples[1] = "Factory/Drums/Kick.wav"
        edits.wavetables[2] = "42"
        let route = PigmentsRouteID(destination: "F1 Cutoff", source: "Macro 2")
        edits.routeAdds[route] = 0.75
        let p = CatalogParam(id: 165, name: "Cutoff", key: "Filter1_Cutoff")
        let result = try XCTUnwrap(edits.updatedArchive(from: base, values: [1: 0.375], paramAtIndex: [1: p], catalog: catalog))
        let patch = try PigmentsArchive(data: result.serialized())
        XCTAssertEqual(patch.samplePath(engine: 1), edits.samples[1])
        XCTAssertEqual(patch.blob("Engine2_WavetablePresetName")?.count, 64)
        XCTAssertEqual(patch.value("Engine2_WavetablePresetName"), "42")
        XCTAssertEqual(patch.double(route.key), 0.75)
        XCTAssertEqual(patch.double("Filter1_Cutoff"), 0.375)
    }

    func testAllFactoryPresetsRoundTripByteIdentical() throws {
        let files = Fixtures.nksFiles
        try XCTSkipIf(files.isEmpty, "Pigments factory presets not installed")
        let lock = NSLock()
        var failures = [String]()
        var total = 0
        DispatchQueue.concurrentPerform(iterations: files.count) { i in
            do {
                let file = try NKSFFile(url: files[i])
                let archive = try PigmentsArchive(data: file.archiveData)
                let same = archive.serialized() == file.archiveData
                lock.lock()
                total += 1
                if !same || archive.version == nil || archive.floatCount < 1000 { failures.append("\(files[i].lastPathComponent) same=\(same) version=\(archive.version ?? "nil") floats=\(archive.floatCount)") }
                lock.unlock()
            } catch {
                lock.lock()
                failures.append("\(files[i].lastPathComponent): \(error)")
                lock.unlock()
            }
        }
        XCTAssertEqual(total, files.count)
        XCTAssertEqual(failures, [])
    }

    func testSetUpdatesValueOnly() throws {
        var a = try Fixtures.archive("small-7.0.state")
        let before = a.serialized()
        a.set("Engine1_ModuleType", "0.25")
        a.setDouble("Macro1", 1.0 / 3.0)
        let reparsed = try PigmentsArchive(data: a.serialized())
        XCTAssertEqual(reparsed.value("Engine1_ModuleType"), "0.25")
        XCTAssertEqual(reparsed.value("Macro1"), "0.33333334")
        XCTAssertEqual(reparsed.floatCount, 85)
        XCTAssertEqual(reparsed.blobCount, 15)
        XCTAssertNotEqual(a.serialized(), before)
        a.set("Engine1_ModuleType", "0")
        a.set("Macro1", try XCTUnwrap(try Fixtures.archive("small-7.0.state").value("Macro1")))
        XCTAssertEqual(a.serialized(), before)
    }

    func testInsertAndRemoveRouteUpdatesCountsAndKeepsOrder() throws {
        var a = try Fixtures.archive("small-7.0.state")
        let key = "Modulations_F1 Cutoff_LFO 2_Amount"
        XCTAssertFalse(a.contains(key))
        a.insert(key: key, value: "0.75")
        a.insert(key: "Modulations_F1 Cutoff_LFO 2_SideChainAmount", value: "0.5")
        var reparsed = try PigmentsArchive(data: a.serialized())
        XCTAssertEqual(reparsed.floatCount, 87)
        XCTAssertEqual(reparsed.blobCount, 15)
        XCTAssertEqual(reparsed.double(key), 0.75)
        let mods = reparsed.keys(prefix: "Modulations_")
        XCTAssertEqual(mods, mods.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) })
        XCTAssertTrue(mods.contains(key))
        // Insertion is exactly where std::map would put it: right after the other F1 Cutoff routes.
        let all = reparsed.keys()
        XCTAssertEqual(all, all.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) })

        XCTAssertTrue(reparsed.remove(key: key))
        XCTAssertTrue(reparsed.remove(key: "Modulations_F1 Cutoff_LFO 2_SideChainAmount"))
        XCTAssertFalse(reparsed.remove(key: key))
        XCTAssertEqual(reparsed.serialized(), try Fixtures.data("small-7.0.state"))
        // Remove an original one too.
        XCTAssertTrue(reparsed.remove(key: "Modulations_Send Level_MW_Amount"))
        let again = try PigmentsArchive(data: reparsed.serialized())
        XCTAssertEqual(again.floatCount, 84)
        XCTAssertNil(again.value("Modulations_Send Level_MW_Amount"))
    }

    func testBlobEditsUpdateLengthPrefixes() throws {
        var a = try Fixtures.archive("small-7.0.state")
        a.set("Macro1_Name", "Wobble")
        XCTAssertEqual(a.blob("Macro1_Name")?.count, 16, "fixed-width names stay NUL padded")
        a.setBlob("Function1_PresetName", Data("Custom curve name".utf8))
        a.insert(key: "Zz_New Text", value: "hello world")
        a.setBlob("Aa_Binary", Data([0, 1, 2, 0xFF, 0x20, 0x31, 0]))
        let r = try PigmentsArchive(data: a.serialized())
        XCTAssertEqual(r.value("Macro1_Name"), "Wobble")
        XCTAssertEqual(r.value("Function1_PresetName"), "Custom curve name")
        XCTAssertEqual(r.blob("Function1_PresetName")?.count, 17)
        XCTAssertEqual(r.value("Zz_New Text"), "hello world")
        XCTAssertTrue(r.isBlob("Zz_New Text"))
        XCTAssertEqual(r.blob("Aa_Binary"), Data([0, 1, 2, 0xFF, 0x20, 0x31, 0]))
        XCTAssertEqual(r.blobCount, 17)
        XCTAssertEqual(r.floatCount, 85)
        // Everything else is unchanged.
        XCTAssertEqual(r.blob("Function1_Data"), a.blob("Function1_Data"))
        XCTAssertEqual(r.value("__STATE__RESERVED__MODIFIED"), try Fixtures.archive("small-7.0.state").value("__STATE__RESERVED__MODIFIED"))
    }

    func testRejectsGarbage() {
        XCTAssertThrowsError(try PigmentsArchive(data: Data("nope".utf8)))
        XCTAssertThrowsError(try PigmentsArchive(data: Data("22 serialization::archive 10 0 7 0 7 1 x".utf8)))
    }

    func testFloatTokenMatchesBoostFormat() {
        XCTAssertEqual(PigmentsArchive.floatToken(1.0 / 3.0), "0.33333334")
        XCTAssertEqual(PigmentsArchive.floatToken(0.25), "0.25")
        XCTAssertEqual(PigmentsArchive.floatToken(1), "1")
        XCTAssertEqual(PigmentsArchive.floatToken(0), "0")
        XCTAssertEqual(PigmentsArchive.floatToken(-0.0), "-0")
        XCTAssertEqual(PigmentsArchive.floatToken(9.9999997e-05), "9.9999997e-05")
    }

    func testNKSFReaderTakesFirstStateAndMetadata() throws {
        let state = try Fixtures.data("small-7.0.state")
        let file = try NKSFFile(data: Fixtures.nksf(state: state))
        XCTAssertEqual(file.archiveData, state)
        XCTAssertEqual(file.name, "Test Preset")
        XCTAssertEqual(file.types, ["Bass"])
        XCTAssertEqual(file.author, "Me")
        let archive = try PigmentsArchive.fromNKSF(data: Fixtures.nksf(state: state))
        XCTAssertEqual(archive.serialized(), state)
    }

    func testFactoryNKSFStoresTheStateTwice() throws {
        let files = Fixtures.nksFiles
        try XCTSkipIf(files.isEmpty, "Pigments factory presets not installed")
        let raw = try Data(contentsOf: files[0])
        let marker = Data("22 serialization::archive".utf8)
        var count = 0
        var from = raw.startIndex
        while let r = raw.range(of: marker, in: from..<raw.endIndex) {
            count += 1
            from = r.upperBound
        }
        XCTAssertEqual(count, 2)
        let file = try NKSFFile(url: files[0])
        XCTAssertTrue(file.archiveData.last == 10)
    }
}

final class SampleObjectTests: XCTestCase {
    func testSampleObjectsRoundTripAndMatchTheFactoryLayout() throws {
        let path = "Factory/Classic Samples/Vocal/Female Uuh.wav"
        let blob = try XCTUnwrap(PigmentsSampleObject.blob(path: path))
        XCTAssertEqual(blob.count, 289)
        XCTAssertEqual(PigmentsSampleObject.path(blob: blob), path)
        XCTAssertEqual(Array(blob.suffix(4)), [0x01, 44, 0x00, 0x00], "the trailer carries the path length")
        XCTAssertNil(PigmentsSampleObject.blob(path: ""))
        XCTAssertNil(PigmentsSampleObject.blob(path: String(repeating: "a", count: 256)))
        // An empty slot (290 bytes, ending FF 01 FF 01) has no path.
        var empty = Data(blob.prefix(29)) + Data(count: 257)
        empty += Data([0xFF, 0x01, 0xFF, 0x01])
        XCTAssertNil(PigmentsSampleObject.path(blob: empty))

        // Every filled sample object in the factory presets is exactly what `blob(path:)` writes.
        var checked = 0
        for url in Fixtures.nksFiles.prefix(300) {
            guard let file = try? NKSFFile(url: url), let archive = try? PigmentsArchive(data: file.archiveData) else { continue }
            for key in archive.keys(prefix: "Engine") where key.contains("SampleObject") {
                guard let data = archive.blob(key), let found = PigmentsSampleObject.path(blob: data) else { continue }
                XCTAssertEqual(PigmentsSampleObject.blob(path: found), data, "\(url.lastPathComponent) \(key)")
                checked += 1
            }
        }
        if !Fixtures.nksFiles.isEmpty { XCTAssertGreaterThan(checked, 100) }
    }
}
