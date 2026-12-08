import Foundation
import XCTest
@testable import PigmentsKit

final class StructureTests: XCTestCase {
    func testCurrentVersionStructure() throws {
        let s = try Fixtures.structure("small-7.0.state")
        XCTAssertEqual(s.archiveVersion, "7.0.1.6772")
        XCTAssertEqual(s.engineType(1), "Analog")
        XCTAssertEqual(s.engineType(2), "Sample")
        XCTAssertFalse(s.engineBypassed(1))
        XCTAssertTrue(s.engineBypassed(2))
        XCTAssertEqual(s.filterType(1), "MS-20")
        XCTAssertEqual(s.filterType(2), "Classic")
        XCTAssertEqual(s.fxType(slot: 1), "ParamEq")
        XCTAssertEqual(s.fxType(slot: 2), "Delay")
        XCTAssertEqual(s.fxType(slot: 4), "None")
        XCTAssertFalse(s.fxBypassed(1))
        XCTAssertNil(s.engineType(3))
        XCTAssertEqual(s.macroNames.count, 4)
        XCTAssertFalse(s.macroNames.contains { $0.isEmpty })
        XCTAssertFalse(s.utilityOn, "no utility keys means the defaults: all sources bypassed")
    }

    func testRoutes() throws {
        let s = try Fixtures.structure("small-7.0.state")
        XCTAssertEqual(s.routes.count, 12)
        let cutoff = try XCTUnwrap(s.routes.first { $0.destination == "F1 Cutoff" && $0.source == "Env 2" })
        XCTAssertEqual(cutoff.amount, 0.71500003, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(cutoff.sideChainAmount), 0.70499998, accuracy: 1e-7)
        XCTAssertNotNil(s.routes.first { $0.destination == "FX2 Dry/Wet" && $0.source == "Macro 4" })
        XCTAssertNotNil(s.routes.first { $0.destination == "Send Level" && $0.source == "MW" })
        XCTAssertEqual(s.routedSources, ["Macro 1", "Macro 2", "Macro 3", "Macro 4", "Env 2", "Velo", "MW"])
        XCTAssertTrue(s.routedDestinations.contains("F1 Resonance"))
        XCTAssertEqual(s.routes.first?.key, "Modulations_Engine1 Volume_Macro 2_Amount")
    }

    func testOlderPresetsUseTheScaleOfTheVersionThatSavedThem() throws {
        // Pigments 0.9.3 stored engine type as index/(2-1), filters over 8 items, effects over 14.
        let s = try Fixtures.structure("small-0.9.state")
        XCTAssertEqual(s.archiveVersion, "0.9.3.458")
        XCTAssertEqual(s.engineType(1), "Analog")
        XCTAssertEqual(s.engineType(2), "Wavetable")
        XCTAssertEqual(s.filterType(1), "Mini")
        XCTAssertEqual(s.filterType(2), "Matrix 12")
        XCTAssertTrue(s.filterBypassed(2))
        XCTAssertEqual(s.fxType(slot: 1), "ParamEq")
        XCTAssertEqual(s.fxType(slot: 2), "Delay")
    }

    func testArchiveValueEncodesInTheArchivesOwnScale() throws {
        let catalog = try Fixtures.catalog()
        let now = try Fixtures.structure("small-7.0.state")
        XCTAssertEqual(try XCTUnwrap(now.archiveValue(forType: "Wavetable", kind: .engine, catalog: catalog)), 0.25, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(now.archiveValue(forType: "Modal", kind: .engine, catalog: catalog)), 1, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(now.archiveValue(forType: "MS-20", kind: .filter, catalog: catalog)), 10.0 / 15.0, accuracy: 1e-7)
        XCTAssertEqual(try XCTUnwrap(now.archiveValue(forType: "Delay", kind: .fx, catalog: catalog)), 8.0 / 23.0, accuracy: 1e-7)
        XCTAssertNil(now.archiveValue(forType: "Nonsense", kind: .engine, catalog: catalog))

        let old = try Fixtures.structure("small-0.9.state")
        XCTAssertEqual(try XCTUnwrap(old.archiveValue(forType: "Wavetable", kind: .engine, catalog: catalog)), 1, accuracy: 1e-7)
        XCTAssertNil(old.archiveValue(forType: "Sample", kind: .engine, catalog: catalog), "0.9 had no Sample engine")
        XCTAssertEqual(try XCTUnwrap(old.archiveValue(forType: "Mini", kind: .filter, catalog: catalog)), 2.0 / 7.0, accuracy: 1e-6)
    }

    func testEditedTypeReadsBack() throws {
        let catalog = try Fixtures.catalog()
        var archive = try Fixtures.archive("small-7.0.state")
        let structure = PigmentsStructure(archive: archive, catalog: catalog)
        archive.setDouble("Engine1_ModuleType", try XCTUnwrap(structure.archiveValue(forType: "Harmonic", kind: .engine, catalog: catalog)))
        let reparsed = try PigmentsArchive(data: archive.serialized())
        XCTAssertEqual(PigmentsStructure(archive: reparsed, catalog: catalog).engineType(1), "Harmonic")
        XCTAssertEqual(reparsed.floatCount, 85)
    }

    func testRouteEditsAppearInStructure() throws {
        let catalog = try Fixtures.catalog()
        var archive = try Fixtures.archive("small-7.0.state")
        archive.setDouble("Modulations_F1 Volume_LFO 3_Amount", 0.8)
        let s = PigmentsStructure(archive: archive, catalog: catalog)
        XCTAssertEqual(s.routes.count, 13)
        XCTAssertTrue(s.routedSources.contains("LFO 3"))
    }

    func testFactoryPresetsHaveKnownTypes() throws {
        let files = Fixtures.nksFiles
        try XCTSkipIf(files.isEmpty, "Pigments factory presets not installed")
        // Every factory preset's choice values land exactly on an item of the list of the version that saved it.
        let catalog = try Fixtures.catalog()
        var checked = 0
        for file in stride(from: 0, to: files.count, by: 37).map({ files[$0] }) {
            let s = PigmentsStructure(archive: try PigmentsArchive.fromNKSF(url: file), catalog: catalog)
            XCTAssertNotNil(s.engineType(1), file.lastPathComponent)
            XCTAssertNotNil(s.filterType(1), file.lastPathComponent)
            for slot in 1...9 { XCTAssertNotNil(s.fxType(slot: slot), "\(file.lastPathComponent) FX\(slot)") }
            checked += 1
        }
        XCTAssertGreaterThan(checked, 40)
    }

    func testRealPresetStructure() throws {
        let url = Fixtures.nksDirectory.appendingPathComponent("Acid Ms Lead.nksf")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: url.path), "Pigments factory presets not installed")
        let s = PigmentsStructure(archive: try PigmentsArchive.fromNKSF(url: url), catalog: try Fixtures.catalog())
        XCTAssertEqual(s.engineType(1), "Analog")
        XCTAssertEqual(s.filterType(1), "MS-20")
        XCTAssertEqual(s.macroNames, ["Brightness", "Timbre", "Time", "FX"])
    }

    func testRestampingKeepsTheTypesAndUnlocksNewerOnes() throws {
        let catalog = try Fixtures.catalog()
        let old = try Fixtures.archive("small-0.9.state")
        let before = PigmentsStructure(archive: old, catalog: catalog)
        let new = try XCTUnwrap(old.restamped(version: "7.0.1.6772", catalog: catalog))
        let reparsed = try PigmentsArchive(data: new.serialized())
        XCTAssertEqual(reparsed.version, "7.0.1.6772")
        XCTAssertEqual(reparsed.floatCount, old.floatCount, "no key is added or dropped")
        XCTAssertEqual(reparsed.blobCount, old.blobCount)
        let after = PigmentsStructure(archive: reparsed, catalog: catalog)
        for n in 1...2 {
            XCTAssertEqual(after.engineType(n), before.engineType(n))
            XCTAssertEqual(after.filterType(n), before.filterType(n))
            XCTAssertEqual(after.filterBypassed(n), before.filterBypassed(n))
        }
        for slot in 1...9 { XCTAssertEqual(after.fxType(slot: slot), before.fxType(slot: slot), "FX \(slot)") }
        XCTAssertNotNil(after.archiveValue(forType: "Modal", kind: .engine, catalog: catalog))
        XCTAssertNotNil(after.archiveValue(forType: "Rage", kind: .filter, catalog: catalog))
        XCTAssertNotNil(after.archiveValue(forType: "Corroder", kind: .fx, catalog: catalog))
        // Only the version token changed in the header; everything after it is untouched.
        XCTAssertEqual(old.value("Engine1_Coarse"), reparsed.value("Engine1_Coarse"))

        var bad = old
        XCTAssertFalse(bad.setVersion("7.0"), "a version is four numbers")
        XCTAssertEqual(bad.version, "0.9.3.458")
    }
}
