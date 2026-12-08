import Foundation
import PigmentsKit
import XCTest
@testable import MK3LiveHost

/// The Pigments library: compiled scratch loads, the User source, index cache, version gate and init templates.
/// Everything is written under a temp directory; the real User Library and Application Support are never touched.
final class PigmentsLibraryTests: XCTestCase {
    private let factoryDir = URL(fileURLWithPath: "/Library/Arturia/Pigments/Third Party/Native Instruments/presets")
    private var temp: URL!

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("pigments-library-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temp)
    }

    private func requirePigments() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: factoryDir.appendingPathComponent("Default.nksf").path), "Pigments presets are not installed")
        try XCTSkipUnless(PigmentsExporter.defaultTemplateURL() != nil, "dist/MK3 Studio Bench Project/MK3 Pigments.adg is missing")
        try XCTSkipUnless(PigmentsCatalog.bundled() != nil, "Pigments catalog is missing")
    }

    /// A library whose NKS directory holds copies of the named factory presets and whose every other path is under `temp`.
    private func makeLibrary(presets: [String] = ["Default", "Granular Pad"], plist: URL? = nil) throws -> PigmentsLibrary {
        let nks = temp.appendingPathComponent("nks")
        try FileManager.default.createDirectory(at: nks, withIntermediateDirectories: true)
        for name in presets {
            let target = nks.appendingPathComponent(name + ".nksf")
            if !FileManager.default.fileExists(atPath: target.path) {
                try FileManager.default.copyItem(at: factoryDir.appendingPathComponent(name + ".nksf"), to: target)
            }
        }
        return PigmentsLibrary(marksURL: temp.appendingPathComponent("marks.json"), nksDir: nks, cacheFile: temp.appendingPathComponent("index.json"),
                               libraryRoot: temp.appendingPathComponent("User Library"), storeDirectory: temp.appendingPathComponent("state"),
                               versionPlists: plist.map { [$0] } ?? [])
    }

    private func defaultArchive() throws -> Data {
        try NKSFFile(url: factoryDir.appendingPathComponent("Default.nksf")).archiveData
    }

    private func xml(of adg: URL) throws -> String {
        String(decoding: try Gzip.decompress(Data(contentsOf: adg)), as: UTF8.self)
    }

    private func scratch(_ library: PigmentsLibrary, _ archive: Data, boost: Set<String> = []) throws -> (parts: [String], id: String, window: PigmentsWindow) {
        let done = expectation(description: "scratch")
        var output: Result<(parts: [String], id: String, window: PigmentsWindow), Error>?
        library.writeScratch(archive: archive, libraryRoot: library.libraryRoot, boost: boost) { output = $0; done.fulfill() }
        wait(for: [done], timeout: 20)
        return try XCTUnwrap(output).get()
    }

    // MARK: - Scratch

    func testScratchSlotsAlternateAndWriteAParsableRack() throws {
        try requirePigments()
        let library = try makeLibrary()
        let archive = try defaultArchive()
        let first = try scratch(library, archive)
        let second = try scratch(library, archive)
        let third = try scratch(library, archive)
        let folder = ["Presets", "Instruments", "MK3Live Pigments", "_Scratch"]
        XCTAssertEqual(first.parts, folder + ["MK3 Pigments A.adg"])
        XCTAssertEqual(second.parts, folder + ["MK3 Pigments B.adg"])
        XCTAssertEqual(third.parts, folder + ["MK3 Pigments A.adg"])

        let file = first.parts.reduce(library.libraryRoot) { $0.appendingPathComponent($1) }
        let text = try xml(of: file)
        let id = PigmentsID.make(archive: archive)
        XCTAssertEqual(first.id, id)
        XCTAssertTrue(text.contains("Value=\"\(PigmentsID.chainName(id: id))\""), "chain name carries the state id")
        XCTAssertEqual(text.components(separatedBy: "<PluginParameterSettings ").count - 1, first.window.params.count)
        XCTAssertEqual(first.window.params.count, 128)
        XCTAssertTrue(text.contains("<StoredAllParameters Value=\"true\" />"))
        XCTAssertEqual(try ADGWriter.archive(fromADG: file), archive, "the Rack's ProcessorState is the archive")
        XCTAssertEqual(library.store.load(id: id), archive, "the state is saved under its id")
    }

    func testScratchBoostChangesTheWindow() throws {
        try requirePigments()
        let library = try makeLibrary()
        let archive = try defaultArchive()
        let plain = try scratch(library, archive)
        let boosted = try scratch(library, archive, boost: ["lfo1"])
        let saved = library.store.savedWindows(for: plain.id).windows
        XCTAssertEqual(saved.first { $0.boost == ["lfo1"] }?.params, boosted.window.params.map(\.id))
        XCTAssertEqual(saved.first { $0.boost.isEmpty }?.params, plain.window.params.map(\.id))
        XCTAssertNotEqual(plain.window.params.map(\.id), boosted.window.params.map(\.id))
        XCTAssertTrue(boosted.window.params.contains { $0.section == "lfo1" })
    }

    func testScratchRejectsGarbage() throws {
        try requirePigments()
        let library = try makeLibrary()
        let done = expectation(description: "scratch")
        var failed = false
        library.writeScratch(archive: Data("not an archive".utf8), libraryRoot: library.libraryRoot, boost: []) {
            if case .failure = $0 { failed = true }
            done.fulfill()
        }
        wait(for: [done], timeout: 10)
        XCTAssertTrue(failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: library.libraryRoot.appendingPathComponent("Presets").path))
    }

    // MARK: - User patches

    func testSaveIndexLoadRoundtripWithSidecar() throws {
        try requirePigments()
        let library = try makeLibrary()
        let archive = try defaultArchive()
        let parts = try library.saveUserPatch(name: "My / Pad", archive: archive, macroNames: ["Bright", "Move", "Air", "Drive"],
                                              types: ["Synth Pad"], libraryRoot: library.libraryRoot)
        XCTAssertEqual(parts, ["Presets", "Instruments", "MK3Live Pigments", "User", "My - Pad.adg"])
        let adg = parts.reduce(library.libraryRoot) { $0.appendingPathComponent($1) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: adg.path))
        let sidecarURL = adg.deletingPathExtension().appendingPathExtension("json")
        let sidecar = try JSONDecoder().decode(PigmentsPatchSidecar.self, from: Data(contentsOf: sidecarURL))
        XCTAssertEqual(sidecar, PigmentsPatchSidecar(name: "My / Pad", types: ["Synth Pad"], characters: [], macroNames: ["Bright", "Move", "Air", "Drive"],
                                                    id: PigmentsID.make(archive: archive), bank: "User", author: ""))
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: sidecarURL)) as? [String: Any]
        XCTAssertEqual(Set(raw?.keys.map { $0 } ?? []), ["name", "types", "characters", "macroNames", "id", "bank", "author"])
        XCTAssertTrue(try xml(of: adg).contains(PigmentsID.chainName(id: sidecar.id)))

        // Index: factory + user merged, user patches in bank "User".
        let loaded = expectation(description: "loaded")
        library.onChange = { if library.loaded { loaded.fulfill() } }
        library.loadIfNeeded()
        wait(for: [loaded], timeout: 20)
        library.onChange = nil
        XCTAssertEqual(library.factoryPresets.count, 2)
        let user = try XCTUnwrap(library.allPresets.first { $0.bank == "User" })
        XCTAssertEqual(library.allPresets.last, user, "user patches follow the factory presets")
        XCTAssertEqual(user.name, "My / Pad")
        XCTAssertEqual(user.types, ["Synth Pad"])
        XCTAssertEqual(user.macroNames, ["Bright", "Move", "Air", "Drive"])
        XCTAssertEqual(user.adgPath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, adg.resolvingSymlinksInPath().path)
        XCTAssertTrue(library.availableBanks.contains("User"))
        XCTAssertEqual(try library.archive(for: user), archive, "archive(for:) reads the ProcessorState of the .adg")
        let factory = try XCTUnwrap(library.allPresets.first { $0.name == "Default" })
        XCTAssertEqual(try library.archive(for: factory), archive)

        // Saving a second patch shows up without a reload.
        _ = try library.saveUserPatch(name: "Second", archive: archive, macroNames: [], types: [], libraryRoot: library.libraryRoot)
        XCTAssertEqual(library.allPresets.filter { $0.bank == "User" }.map(\.name), ["My / Pad", "Second"])
        XCTAssertEqual(library.allPresets.first { $0.name == "Second" }?.macroNames.count, 4)

        // Favorites and recent work for user patches.
        XCTAssertTrue(library.availableBanks.contains("Init"), "the Init templates are a bank of their own")
        while library.selectedBank != "User" && library.selectedBank != library.availableBanks.last { library.cycleBank(1) }
        XCTAssertEqual(library.selectedBank, "User")
        XCTAssertEqual(library.currentPreset?.name, "My / Pad")
        library.toggleFavorite()
        XCTAssertTrue(library.isFavorite(user))
        library.markLoaded(user)
        XCTAssertEqual(library.recent.first, user.nksfPath)
        library.clearFilters()
        library.cycleCollection()
        XCTAssertEqual(library.collection, .favorites)
        XCTAssertEqual(library.filtered.map(\.name), ["My / Pad"])

        // Rack names resolve to presets; user patches win.
        XCTAssertEqual(library.preset(matchingRackName: "My - Pad")?.adgPath.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, adg.resolvingSymlinksInPath().path)
        XCTAssertEqual(library.preset(matchingRackName: "default")?.name, "Default")
        XCTAssertNil(library.preset(matchingRackName: "No Such Rack"))
    }

    // MARK: - Index cache

    func testIndexCacheIsValidatedByNamesAndModificationTimes() throws {
        try requirePigments()
        let library = try makeLibrary()
        let user = PigmentsLibrary.userDirectory(libraryRoot: library.libraryRoot)
        func load() -> PigmentsIndexResult { PigmentsLibrary.loadIndex(nksDir: library.nksDir, userDir: user, cacheFile: library.cacheFile) }

        let first = load()
        XCTAssertTrue(first.factoryRescanned)
        XCTAssertEqual(first.factory.count, 2)
        let again = load()
        XCTAssertFalse(again.factoryRescanned)
        XCTAssertFalse(again.userRescanned)
        XCTAssertEqual(again.factory, first.factory)
        library.publishFactoryIndex(again.factory)
        let id = PigmentsID.make(archive: try defaultArchive())
        XCTAssertEqual(again.factory.first { $0.name == "Default" }?.id, id)
        XCTAssertEqual(try XCTUnwrap(library.store.load(id: id)), try defaultArchive())

        // Same names, newer modification time.
        let target = library.nksDir.appendingPathComponent("Default.nksf")
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(120)], ofItemAtPath: target.path)
        XCTAssertTrue(load().factoryRescanned)
        XCTAssertFalse(load().factoryRescanned)

        // Same file count, different names.
        try FileManager.default.moveItem(at: target, to: library.nksDir.appendingPathComponent("Renamed.nksf"))
        let renamed = load()
        XCTAssertTrue(renamed.factoryRescanned)
        XCTAssertEqual(Set(renamed.factory.map(\.nksfPath)).count, 2)

        // User patches: a new patch, then an edited sidecar.
        _ = try library.saveUserPatch(name: "Cached", archive: try defaultArchive(), macroNames: [], types: ["Bass"], libraryRoot: library.libraryRoot)
        let withUser = load()
        XCTAssertFalse(withUser.factoryRescanned)
        XCTAssertTrue(withUser.userRescanned || withUser.user.count == 1)
        XCTAssertEqual(withUser.user.map(\.name), ["Cached"])
        XCTAssertFalse(load().userRescanned)
        let sidecar = user.appendingPathComponent("Cached.json")
        var edited = try JSONDecoder().decode(PigmentsPatchSidecar.self, from: Data(contentsOf: sidecar))
        edited.types = ["Lead"]
        try JSONEncoder().encode(edited).write(to: sidecar)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(240)], ofItemAtPath: sidecar.path)
        let afterEdit = load()
        XCTAssertTrue(afterEdit.userRescanned)
        XCTAssertEqual(afterEdit.user.first?.types, ["Lead"])

        // An index written by the old (version 1) format is ignored.
        try Data(#"{"version":1,"count":2,"presets":[]}"#.utf8).write(to: library.cacheFile)
        XCTAssertTrue(load().factoryRescanned)
    }

    // MARK: - Version gate

    func testStructuralEditsNeedTheCatalogsPigmentsVersion() throws {
        let catalog = try XCTUnwrap(PigmentsCatalog.bundled(), "catalog.json")
        func library(version: String?) throws -> PigmentsLibrary {
            var plist: URL?
            if let version {
                let url = temp.appendingPathComponent("\(UUID().uuidString).plist")
                try PropertyListSerialization.data(fromPropertyList: ["CFBundleVersion": version], format: .xml, options: 0).write(to: url)
                plist = url
            }
            return PigmentsLibrary(marksURL: temp.appendingPathComponent("marks.json"), nksDir: temp, cacheFile: temp.appendingPathComponent("index.json"),
                                   libraryRoot: temp, storeDirectory: temp.appendingPathComponent("state"), versionPlists: plist.map { [$0] } ?? [])
        }
        let matching = try library(version: catalog.pigmentsVersion)
        XCTAssertEqual(matching.installedVersion, catalog.pigmentsVersion)
        XCTAssertTrue(matching.structuralEditsAllowed)
        let newer = try library(version: "99.0.0.1")
        XCTAssertEqual(newer.installedVersion, "99.0.0.1")
        XCTAssertFalse(newer.structuralEditsAllowed)
        let missing = try library(version: nil)
        XCTAssertNil(missing.installedVersion)
        XCTAssertFalse(missing.structuralEditsAllowed)
        XCTAssertEqual(matching.catalog?.pigmentsVersion, catalog.pigmentsVersion)
    }

    // MARK: - Init templates

    func testInitTemplatesResolveForEveryEngineType() throws {
        try requirePigments()
        let library = PigmentsLibrary(marksURL: temp.appendingPathComponent("marks.json"), nksDir: factoryDir, cacheFile: temp.appendingPathComponent("index.json"),
                                      libraryRoot: temp, storeDirectory: temp.appendingPathComponent("state"), versionPlists: [])
        let catalog = try XCTUnwrap(library.catalog)
        for engine in ["Analog", "Wavetable", "Sample", "Harmonic", "Modal"] {
            let base = try XCTUnwrap(library.initTemplate(engineType: engine), "\(engine) has a base preset")
            XCTAssertEqual(base.name, PigmentsLibrary.initRecipes[engine]?.basePreset)
            let archive = try XCTUnwrap(library.initArchive(engineType: engine), "\(engine) init archive")
            let structure = PigmentsStructure(archive: try PigmentsArchive(data: archive), catalog: catalog)
            XCTAssertEqual(structure.engineType(1), engine)
            XCTAssertFalse(structure.engineBypassed(1))
            XCTAssertTrue(structure.routes.isEmpty, "\(engine) init has no mod routes")
            XCTAssertEqual(structure.archiveVersion, catalog.pigmentsVersion, "\(engine) init is stamped with the catalog's version")
            // Every type of this Pigments is reachable from the Init's Structure menu.
            for kind in [(PigmentsTypeKind.engine, catalog.enums.engineTypes), (.filter, catalog.enums.filterTypes), (.fx, catalog.enums.fxTypes)] {
                for type in kind.1 where !type.name.hasSuffix("Deprecated") {
                    XCTAssertNotNil(structure.archiveValue(forType: type.name, kind: kind.0, catalog: catalog), "\(engine) init can switch to \(type.name)")
                }
            }
            XCTAssertTrue(PigmentsLibrary.initRecipes[engine] != nil)
        }
        // The Inits are browsable: bank and type "Init", built on load.
        library.factoryPresets = PigmentsLibrary.loadIndex(nksDir: factoryDir, userDir: temp.appendingPathComponent("u"), cacheFile: temp.appendingPathComponent("index2.json")).factory
        let inits = library.initPresets()
        XCTAssertEqual(inits.map(\.name), ["Init Analog", "Init Wavetable", "Init Sample", "Init Harmonic", "Init Modal"])
        XCTAssertTrue(inits.allSatisfy { $0.bank == "Init" && $0.types == ["Init"] })
        let modal = try XCTUnwrap(inits.last)
        let modalState = PigmentsStructure(archive: try PigmentsArchive(data: try library.archive(for: modal)), catalog: catalog)
        XCTAssertEqual(modalState.engineType(1), "Modal")
        library.applyIndex()
        XCTAssertTrue(library.availableBanks.contains("Init"))
        XCTAssertNil(library.initTemplate(engineType: "Granular"))
        XCTAssertNil(library.initArchive(engineType: "Granular"))
        // The derived archives load into a window like any other state.
        let analog = try XCTUnwrap(library.initArchive(engineType: "Analog"))
        let structure = PigmentsStructure(archive: try PigmentsArchive(data: analog), catalog: catalog)
        let window = WindowCompiler.compile(structure: structure, catalog: catalog)
        XCTAssertTrue(window.params.contains { $0.requires?.slot == "engine1" && $0.name.hasPrefix("Osc") || $0.section == "engine1" })
    }

    // MARK: - Wavetables

    func testWavetableNamesComeFromTheFactoryPresetsAndKnownMiscTables() throws {
        let wt = temp.appendingPathComponent("wt"), misc = temp.appendingPathComponent("misc")
        try FileManager.default.createDirectory(at: wt, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: misc, withIntermediateDirectories: true)
        for name in ["Sin to Square.wt", "3OSC.wt", "acid Binge.wt", "readme.txt"] { try Data().write(to: wt.appendingPathComponent(name)) }
        for name in ["Lanark.wav", "Max Table.wav", "Minor Bass 2.wav"] { try Data().write(to: misc.appendingPathComponent(name)) }
        XCTAssertEqual(PigmentsLibrary.wavetableNames(factoryDirectory: wt, miscDirectory: misc),
                       ["3OSC", "acid Binge", "Lanark", "Minor Bass 2", "Sin to Square"])
        XCTAssertEqual(PigmentsLibrary.wavetableNames(factoryDirectory: temp.appendingPathComponent("none"), miscDirectory: temp.appendingPathComponent("none")), [])

        // On this machine: the names factory presets actually store.
        guard FileManager.default.fileExists(atPath: PigmentsLibrary.defaultWavetableDirectory.path) else { return }
        let names = PigmentsLibrary(marksURL: temp.appendingPathComponent("m.json"), nksDir: temp, cacheFile: temp.appendingPathComponent("i.json"),
                                    libraryRoot: temp, storeDirectory: temp, versionPlists: []).wavetableNames()
        XCTAssertTrue(names.contains("Sin to Square"))
        XCTAssertTrue(names.contains("FM Sine Foldback"))
        XCTAssertFalse(names.contains { $0.hasSuffix(".wt") })
    }

    // MARK: - Bulk export

    func testRegenerateExportsWritesCompiledRacksIntoTheLibrary() throws {
        try requirePigments()
        let library = try makeLibrary()
        let done = expectation(description: "regenerate")
        var count = -1
        var lastProgress = (0, 0)
        library.regenerateExports(libraryRoot: library.libraryRoot, progress: { lastProgress = ($0, $1) }, completion: { count = $0; done.fulfill() })
        wait(for: [done], timeout: 60)
        XCTAssertEqual(count, 2)
        XCTAssertEqual(lastProgress.0, 2)
        XCTAssertEqual(lastProgress.1, 2)
        let preset = try XCTUnwrap(PigmentsLibrary.loadIndex(nksDir: library.nksDir, userDir: temp, cacheFile: temp.appendingPathComponent("x.json")).factory.first { $0.name == "Default" })
        let file = (PigmentsLibrary.rackFolder + [PigmentsExporter.safeName(preset.primaryType), "Default.adg"]).reduce(library.libraryRoot) { $0.appendingPathComponent($1) }
        let text = try xml(of: file)
        XCTAssertTrue(text.contains(PigmentsID.chainName(id: PigmentsID.make(archive: try defaultArchive()))))
        XCTAssertEqual(text.components(separatedBy: "<PluginParameterSettings ").count - 1, 128)
    }
}
