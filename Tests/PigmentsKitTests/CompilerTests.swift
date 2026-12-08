import Foundation
import XCTest
@testable import PigmentsKit

final class CompilerTests: XCTestCase {
    var catalog: PigmentsCatalog!
    var structure: PigmentsStructure!

    override func setUpWithError() throws {
        catalog = try Fixtures.catalog()
        structure = try Fixtures.structure("small-7.0.state")
    }

    private func ids(_ w: PigmentsWindow) -> Set<Int> { Set(w.params.map(\.id)) }

    func testFixtureCatalogHasUniqueIds() {
        XCTAssertEqual(Set(catalog.params.map(\.id)).count, catalog.params.count)
    }

    func testRespectsLimitAndLayoutAgreesWithParams() {
        for limit in [0, 1, 5, 20, 60, 128] {
            let w = WindowCompiler.compile(structure: structure, catalog: catalog, limit: limit)
            XCTAssertLessThanOrEqual(w.params.count, limit)
            XCTAssertEqual(Set(w.params.map(\.id)).count, w.params.count, "no duplicates")
            var live = 0
            for section in w.sections {
                for page in section.subpages {
                    XCTAssertEqual(page.slots.count, 8)
                    for case let slot? in page.slots {
                        if case .live(let index, let param) = slot {
                            live += 1
                            XCTAssertEqual(w.params[index - 1], param, "index is position + 1")
                        }
                    }
                }
            }
            XCTAssertEqual(live, w.params.count, "every windowed parameter appears in the layout")
        }
    }

    func testDefaultLimitIs128() {
        let w = WindowCompiler.compile(structure: structure, catalog: catalog)
        XCTAssertEqual(w.limit, 128)
        XCTAssertLessThanOrEqual(w.params.count, 128)
    }

    func testDeterministic() throws {
        for name in ["small-7.0.state", "small-0.9.state"] {
            let s = try Fixtures.structure(name)
            let a = WindowCompiler.compile(structure: s, catalog: catalog, limit: 40)
            let b = WindowCompiler.compile(structure: s, catalog: catalog, limit: 40)
            XCTAssertEqual(a, b)
            XCTAssertEqual(ADGWriter.parameterSettings(for: a), ADGWriter.parameterSettings(for: b))
        }
    }

    func testMacrosComeFirst() {
        let w = WindowCompiler.compile(structure: structure, catalog: catalog, limit: 30)
        XCTAssertEqual(w.params.prefix(4).map(\.name), ["Macro 1", "Macro 2", "Macro 3", "Macro 4"])
    }

    func testRoutedDestinationsAndActiveModulesAreIncluded() {
        let w = WindowCompiler.compile(structure: structure, catalog: catalog, limit: 40)
        let present = ids(w)
        // Destinations that have a route: F1 Cutoff, F1 Resonance, FX2 Dry/Wet, Engine 1 Volume, Env 2 Attack.
        for id in [165, 166, 283, 160, 13] { XCTAssertTrue(present.contains(id), "param \(id)") }
        // Active engine 1 (Analog) params, the active filter's amp envelope, routed modulators.
        XCTAssertTrue(present.contains(1110))
        XCTAssertTrue(present.contains(5))
        XCTAssertTrue(present.contains(14), "Env 2 is routed")
    }

    func testParamsThatDontFitTheStructureAreNotOnAnyPage() {
        let w = WindowCompiler.compile(structure: structure, catalog: catalog, limit: 128)
        let engine1 = w.section("engine1")!
        let names = engine1.subpages.flatMap { $0.slots.compactMap { $0?.param.name } }
        XCTAssertTrue(names.contains { $0.hasPrefix("Analog 1") })
        XCTAssertFalse(names.contains { $0.hasPrefix("Wavetable 1") })
        XCTAssertFalse(names.contains { $0.hasPrefix("Sample 1") })
        // Engine 2 is a Sample engine: Sample params only.
        let engine2 = w.section("engine2")!.subpages.flatMap { $0.slots.compactMap { $0?.param.name } }
        XCTAssertTrue(engine2.contains { $0.hasPrefix("Sample 2") })
        // Filter 1 is MS-20: no Comb/Classic pages.
        let filter1 = w.section("filter1")!.subpages.map(\.title)
        XCTAssertEqual(filter1, ["Main"])
        // FX slot 2 is a Delay, slot 1 is a ParamEq (neither Reverb nor Delay in the fixture for slot 1).
        XCTAssertTrue(w.section("fxA2")!.subpages.map(\.title).contains("Delay"))
        XCTAssertFalse(w.section("fxA2")!.subpages.map(\.title).contains("Reverb"))
        XCTAssertEqual(w.section("fxA1")!.subpages.map(\.title), ["Main"])
    }

    func testLeftOutParametersBecomeHiddenSlots() {
        let tight = WindowCompiler.compile(structure: structure, catalog: catalog, limit: 24)
        let roomy = WindowCompiler.compile(structure: structure, catalog: catalog, limit: 128)
        XCTAssertGreaterThan(tight.sections.reduce(0) { $0 + $1.hiddenCount }, 0)
        XCTAssertEqual(roomy.sections.reduce(0) { $0 + $1.hiddenCount }, 0)
        XCTAssertGreaterThan(roomy.params.count, tight.params.count)
        // Same pages either way; only live/hidden differs.
        XCTAssertEqual(tight.sections.map(\.id), roomy.sections.map(\.id))
        for (a, b) in zip(tight.sections, roomy.sections) {
            XCTAssertEqual(a.subpages.map { $0.slots.map { $0?.param.id } }, b.subpages.map { $0.slots.map { $0?.param.id } })
        }
        let hiddenSection = tight.sections.first { $0.hiddenCount > 0 }!
        XCTAssertEqual(tight.hiddenCount(section: hiddenSection.id), hiddenSection.hiddenCount)
        let hidden = hiddenSection.subpages.flatMap { $0.slots.compactMap { $0 } }.filter { $0.liveIndex == nil }
        XCTAssertEqual(hidden.count, hiddenSection.hiddenCount)
        for slot in hidden { XCTAssertFalse(ids(tight).contains(slot.param.id)) }
    }

    func testBoostRaisesASectionToTopPriority() {
        let plain = WindowCompiler.compile(structure: structure, catalog: catalog, limit: 12)
        XCTAssertFalse(ids(plain).contains(321), "LFO 2 rate is not routed")
        let boosted = WindowCompiler.compile(structure: structure, catalog: catalog, limit: 12, boost: ["lfo2"])
        XCTAssertTrue(ids(boosted).contains(320) || ids(boosted).contains(321))
        XCTAssertEqual(boosted.params.count, 12)
        XCTAssertEqual(boosted, WindowCompiler.compile(structure: structure, catalog: catalog, limit: 12, boost: ["lfo2"]))
        XCTAssertNotEqual(boosted, plain)
        // Boosting the section whose parameter was hidden makes it live.
        XCTAssertGreaterThan(plain.hiddenCount(section: "fxA2"), 0)
        let fx = WindowCompiler.compile(structure: structure, catalog: catalog, limit: 12, boost: ["fxA2"])
        XCTAssertLessThan(fx.hiddenCount(section: "fxA2"), plain.hiddenCount(section: "fxA2"))
    }

    func testBypassedFXAndBypassedEnginesAreDeprioritised() throws {
        var archive = try Fixtures.archive("small-7.0.state")
        archive.setDouble("FX2_Bypass", 1)
        archive.setDouble("Engine1_Bypass", 1)
        let s = PigmentsStructure(archive: archive, catalog: catalog)
        XCTAssertTrue(s.fxBypassed(2))
        // FX 2's Delay parameters (303...) drop out of the window once the slot is bypassed, and never come in because of it.
        var dropped = false
        for limit in stride(from: 20, through: 128, by: 4) {
            let off = ids(WindowCompiler.compile(structure: s, catalog: catalog, limit: limit))
            let on = ids(WindowCompiler.compile(structure: structure, catalog: catalog, limit: limit))
            if on.contains(303) && !off.contains(303) { dropped = true }
            XCTAssertFalse(off.contains(303) && !on.contains(303), "limit \(limit)")
        }
        XCTAssertTrue(dropped)
        // The bypassed engine 1's own parameters are no longer a priority either.
        XCTAssertFalse(ids(WindowCompiler.compile(structure: s, catalog: catalog, limit: 24)).contains(1110))
        XCTAssertTrue(ids(WindowCompiler.compile(structure: structure, catalog: catalog, limit: 24)).contains(1110))
    }

    func testStructureChangeChangesTheWindow() throws {
        var archive = try Fixtures.archive("small-7.0.state")
        archive.setDouble("Engine1_ModuleType", 0.25)
        let s = PigmentsStructure(archive: archive, catalog: catalog)
        XCTAssertEqual(s.engineType(1), "Wavetable")
        let w = WindowCompiler.compile(structure: s, catalog: catalog, limit: 128)
        let names = w.section("engine1")!.subpages.flatMap { $0.slots.compactMap { $0?.param.name } }
        XCTAssertTrue(names.contains { $0.hasPrefix("Wavetable 1") })
        XCTAssertFalse(names.contains { $0.hasPrefix("Analog 1") })
    }

    func testDefaultWindow() {
        let w = WindowCompiler.defaultWindow(catalog: catalog)
        XCTAssertLessThanOrEqual(w.params.count, 128)
        XCTAssertEqual(w, WindowCompiler.defaultWindow(catalog: catalog))
        let present = ids(w)
        XCTAssertEqual(w.params.prefix(4).map(\.name), ["Macro 1", "Macro 2", "Macro 3", "Macro 4"])
        XCTAssertTrue(present.contains(165), "F1 Cutoff")
        XCTAssertTrue(present.contains(1130), "Wavetable engine 1")
        XCTAssertTrue(present.contains(1230), "Wavetable engine 2")
        XCTAssertFalse(present.contains(1110), "no Analog params")
        for k in 0..<9 { XCTAssertTrue(present.contains(205 + 78 * k), "FX slot \(k + 1) Dry/Wet") }
        XCTAssertTrue(present.contains(5) && present.contains(13) && present.contains(17))
        XCTAssertTrue(present.contains(310) && present.contains(320) && present.contains(330))
        XCTAssertEqual(WindowCompiler.defaultWindow(catalog: catalog, limit: 20).params.count, 20)
    }

    func testModulatorSectionMapping() {
        XCTAssertEqual(WindowCompiler.modulatorSection(forSource: "LFO 2"), "lfo2")
        XCTAssertEqual(WindowCompiler.modulatorSection(forSource: "Env 1"), "envAmp")
        XCTAssertEqual(WindowCompiler.modulatorSection(forSource: "Env 3"), "env3")
        XCTAssertEqual(WindowCompiler.modulatorSection(forSource: "Function 1"), "func1")
        XCTAssertEqual(WindowCompiler.modulatorSection(forSource: "Random 3"), "rand3")
        XCTAssertEqual(WindowCompiler.modulatorSection(forSource: "Comb 1"), "comb1")
        XCTAssertNil(WindowCompiler.modulatorSection(forSource: "Macro 1"))
        XCTAssertNil(WindowCompiler.modulatorSection(forSource: "Velo"))
        XCTAssertEqual(WindowCompiler.modulatorSection(forSource: "Env VCA"), "envAmp")
        XCTAssertEqual(WindowCompiler.modulatorSection(forSource: "Func 2"), "func2")
        XCTAssertEqual(WindowCompiler.modulatorSection(forSource: "Turing"), "rand1")
        XCTAssertEqual(WindowCompiler.modulatorSection(forSource: "S&H"), "rand2")
        XCTAssertEqual(WindowCompiler.modulatorSection(forSource: "Binary"), "rand3")
    }

    func testRealCatalogCompilesFactoryPresets() throws {
        let url = Fixtures.directory.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("mac/PigmentsKit/Resources/catalog.json")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: url.path), "Real catalog.json not generated yet")
        let files = Fixtures.nksFiles
        try XCTSkipIf(files.isEmpty, "Pigments factory presets not installed")
        let real = try PigmentsCatalog(url: url)
        XCTAssertEqual(Set(real.params.map(\.id)).count, real.params.count)
        for file in stride(from: 0, to: files.count, by: 61).map({ files[$0] }) {
            let archive = try PigmentsArchive.fromNKSF(url: file)
            let s = PigmentsStructure(archive: archive, catalog: real)
            let w = WindowCompiler.compile(structure: s, catalog: real)
            XCTAssertLessThanOrEqual(w.params.count, 128, file.lastPathComponent)
            XCTAssertGreaterThan(w.params.count, 60, file.lastPathComponent)
            XCTAssertEqual(w, WindowCompiler.compile(structure: s, catalog: real), file.lastPathComponent)
            XCTAssertTrue(w.params.allSatisfy { $0.writable })
            for section in w.sections {
                for case let .live(index, param)? in section.subpages.flatMap(\.slots) { XCTAssertEqual(w.params[index - 1], param) }
            }
            let dest = Set(real.modDestinations.compactMap { d in s.routedDestinations.contains(d.token) ? d.paramId : nil })
            let present = Set(w.params.map(\.id))
            let writable = Set(real.params.filter(\.writable).map(\.id))
            XCTAssertTrue(dest.intersection(writable).isSubset(of: present) || w.params.count == 128, file.lastPathComponent)
        }
        let d = WindowCompiler.defaultWindow(catalog: real)
        XCTAssertLessThanOrEqual(d.params.count, 128)
        XCTAssertGreaterThan(d.params.count, 60)
    }

    func testAcidMsLeadWithRealCatalog() throws {
        let catalogURL = Fixtures.directory.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("mac/PigmentsKit/Resources/catalog.json")
        let nksf = Fixtures.nksDirectory.appendingPathComponent("Acid Ms Lead.nksf")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: catalogURL.path) || !FileManager.default.fileExists(atPath: nksf.path), "needs the real catalog and presets")
        let real = try PigmentsCatalog(url: catalogURL)
        let s = PigmentsStructure(archive: try PigmentsArchive.fromNKSF(url: nksf), catalog: real)
        XCTAssertEqual(s.engineType(1), "Analog")
        XCTAssertEqual(s.filterType(1), "MS-20")
        XCTAssertEqual(s.fxType(slot: 2), "Delay")
        XCTAssertEqual(s.routedSources, ["Macro 1", "Macro 2", "Macro 3", "Macro 4", "Env 2", "Velo", "MW"])
        let w = WindowCompiler.compile(structure: s, catalog: real)
        XCTAssertEqual(w.params.count, 128)
        let names = Set(w.params.map(\.name))
        for name in ["Macro 1", "F1 Cutoff", "F1 Resonance", "Env VCA Attack", "Env 2 Attack", "FX A2 Dry/Wet", "Engine 1 Volume"] {
            XCTAssertTrue(names.contains(name), name)
        }
        XCTAssertEqual(w.params.prefix(4).map(\.name), ["Macro 1", "Macro 2", "Macro 3", "Macro 4"])
        // Engine 2 is bypassed and its Sample page is not in the window; the layout still lists it as hidden.
        XCTAssertEqual(w.section("engine2")?.hiddenCount, w.section("engine2")?.subpages.reduce(0) { $0 + $1.slots.compactMap { $0 }.count })
        XCTAssertEqual(w.section("filter1")?.subpages.map(\.title), ["Main"])
        // The 7.0 ParameterSettings the writer emits agrees with the layout.
        XCTAssertEqual(ADGWriter.parameterSettings(for: w).components(separatedBy: "<PluginParameterSettings ").count - 1, 128)
    }

    /// Random 1–3 parameters depend on the module type; they must reach the window like engine/filter/FX ones.
    func testRandomModuleParametersFollowTheirType() throws {
        let url = Fixtures.directory.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("mac/PigmentsKit/Resources/catalog.json")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: url.path), "Real catalog.json not generated yet")
        let real = try PigmentsCatalog(url: url)
        var s = PigmentsStructure(engineTypes: ["Wavetable", nil], filterTypes: ["MultiMode", nil], fxTypes: Array(repeating: nil, count: 9))
        s.randomTypes = ["Turing", "Sample & Hold", "Binary"]
        let w = WindowCompiler.compile(structure: s, catalog: real, limit: 2400, boost: ["rand1", "rand2", "rand3"])
        for id in ["rand1", "rand2", "rand3"] {
            let names = (w.section(id)?.subpages ?? []).flatMap(\.slots).compactMap { $0 }.count
            XCTAssertGreaterThan(names, 0, "\(id) has no parameters")
        }
        let turing = Set(w.params.filter { $0.section == "rand1" }.map(\.name))
        XCTAssertFalse(turing.contains { $0.hasPrefix("S&H") || $0.hasPrefix("Binary") }, "Turing slot shows another type's controls: \(turing)")
    }

    func testFixtureStateDecodesRandomTypes() throws {
        XCTAssertEqual(structure.randomTypes.count, 3)
        XCTAssertTrue(structure.randomTypes.allSatisfy { $0 != nil })
    }
}
