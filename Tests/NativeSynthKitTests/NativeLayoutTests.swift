import XCTest
@testable import NativeSynthKit

final class NativeLayoutTests: XCTestCase {
    func liveNames(_ cls: String) throws -> [String] {
        let url = try XCTUnwrap(Bundle.module.url(forResource: "live-params", withExtension: "json"))
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let devices = try XCTUnwrap(json?["devices"] as? [String: [String: Any]])
        // Live's tables list names alphabetically, not in LOM order; the binder only cares about names.
        return ["Device On"] + (try XCTUnwrap(devices[cls]?["names"] as? [String]))
    }

    func testEveryBundledSynthBindsEveryParameterExactlyOnce() throws {
        let file = try XCTUnwrap(NativeLayoutFile.bundled())
        XCTAssertEqual(Set(file.devices.keys), ["InstrumentVector", "Drift", "InstrumentMeld", "Operator", "UltraAnalog",
                                                "Collision", "StringStudio", "LoungeLizard", "OriginalSimpler", "DrumCell"])
        for (cls, layout) in file.devices {
            let names = try liveNames(cls)
            let bound = NativeLayoutBinder.bind(cls: cls, layout: layout, names: names)
            let ignored = Set(layout.ignore.compactMap { names.firstIndex(of: $0) })
            let reachable = Set(bound.sections.flatMap { $0.indices + $0.menuIndices })
            XCTAssertEqual(reachable.union(ignored).union([0]), Set(names.indices), cls)
            XCTAssertFalse(reachable.contains(0), cls)
            for section in bound.sections {
                XCTAssertLessThanOrEqual(section.pages.count, NativeLayoutBinder.maxPages, "\(cls)/\(section.id)")
                XCTAssertTrue(section.pages.allSatisfy { $0.indices.count == 8 }, "\(cls)/\(section.id)")
            }
            // Meld builds its Main bank at runtime: its first section stands in for the Sound Knobs.
            XCTAssertEqual(bound.sections.first?.title, cls == "InstrumentMeld" ? "Osc A" : "Main", cls)
        }
    }

    func testWavetableSectionsMenusAndDrawings() throws {
        let layout = try XCTUnwrap(NativeLayoutFile.bundled()?.devices["InstrumentVector"])
        let names = try liveNames("InstrumentVector")
        let bound = NativeLayoutBinder.bind(cls: "InstrumentVector", layout: layout, names: names)
        XCTAssertEqual(bound.mod, "wavetable")
        XCTAssertEqual(bound.groups, ["Main", "Oscillators", "Filters", "Envelopes", "LFOs", "Global"])
        let osc = try XCTUnwrap(bound.sections.first { $0.id == "osc1" })
        XCTAssertEqual(osc.pages[0].indices.first, names.firstIndex(of: "Osc 1 Pos"))
        XCTAssertEqual(osc.menu.map(\.title), ["Category", "Wavetable", "Effect"])
        XCTAssertEqual(osc.menu[1], .param(title: "Wavetable", index: try XCTUnwrap(names.firstIndex(of: "Osc 1 Table")), audition: true))
        let filter = try XCTUnwrap(bound.sections.first { $0.id == "flt1" })
        XCTAssertEqual(filter.drawing?.kind, "filter")
        XCTAssertEqual(filter.drawing?.params["cutoff"], names.firstIndex(of: "Flt 1 Freq"))
        XCTAssertTrue(filter.menu.contains(.prop(title: "Routing", name: "filter_routing")))
        // VARIATION leaves the choices, levels and pitch alone.
        for kept in ["Osc 1 Table", "Volume", "Osc 1 Transp", "Flt 1 On", "Unison Mode"] {
            XCTAssertFalse(bound.randomizable.contains(try XCTUnwrap(names.firstIndex(of: kept))), kept)
        }
        XCTAssertTrue(bound.randomizable.contains(try XCTUnwrap(names.firstIndex(of: "Flt 1 Freq"))))
    }

    func testUnknownNamesGoToMorePagesAndMissingNamesLeaveGaps() throws {
        let layout = NativeLayout(title: "Test", sections: [
            .init(id: "a", title: "A", group: "G", pages: [.init(title: "A", params: ["One", "Gone", "Two"])])])
        let names = ["Device On", "One", "Two"] + (1...10).map { "Extra \($0)" }
        let bound = NativeLayoutBinder.bind(cls: "X", layout: layout, names: names)
        XCTAssertEqual(bound.sections[0].pages[0].indices.prefix(3), [1, nil, 2])
        let more = bound.sections.filter(\.isMore)
        XCTAssertEqual(more.map(\.title), ["More"])
        XCTAssertEqual(more[0].pages.map(\.title), ["More", "More 2"])
        XCTAssertEqual(more[0].indices, Array(3...12))
    }

    func testWithoutALayoutEverythingIsOnMorePagesSplitAtSeven() {
        let names = ["Device On"] + (1...130).map { "P\($0)" }
        let bound = NativeLayoutBinder.bind(cls: "X", layout: nil, names: names)
        XCTAssertEqual(bound.sections.map(\.title), ["More 1", "More 2", "More 3"])
        XCTAssertEqual(bound.sections.flatMap(\.indices).count, 130)
    }

    func testMeldFillsSectionsByPrefixAtRuntime() throws {
        let layout = try XCTUnwrap(NativeLayoutFile.bundled()?.devices["InstrumentMeld"])
        let names = ["Device On", "A Osc Macro 1", "A Osc Macro 2", "A Filter Freq", "A Amp Attack", "A Spread",
                     "B Osc Macro 1", "B Filter Freq", "Volume", "Glide"]
        let bound = NativeLayoutBinder.bind(cls: "InstrumentMeld", layout: layout, names: names)
        func section(_ id: String) -> [String] { bound.sections.first { $0.id == id }.map { $0.indices.map { names[$0] } } ?? [] }
        XCTAssertEqual(section("a_osc"), ["A Osc Macro 1", "A Osc Macro 2"])
        XCTAssertEqual(section("a_flt"), ["A Filter Freq"])
        XCTAssertEqual(section("a_env"), ["A Amp Attack"])
        XCTAssertEqual(section("a_more"), ["A Spread"])
        XCTAssertEqual(section("b_flt"), ["B Filter Freq"])
        XCTAssertEqual(section("global"), ["Volume", "Glide"])
        XCTAssertEqual(bound.groups, ["Engine A", "Engine B", "Global"])
    }

    func testPatchesRoundTripByName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = NativePatchStore(root: root)
        let patch = NativePatch(cls: "Drift", name: "Warm/Bass", values: ["LP Freq": 440, "Gone": 1, "Volume": -6],
                                props: ["voice_mode_index": 1])
        try store.save(patch)
        XCTAssertEqual(store.list("Drift"), ["Warm-Bass"])
        let loaded = try store.load("Drift", name: "Warm-Bass")
        XCTAssertEqual(loaded.values, patch.values)
        let (writes, missing) = loaded.writes(names: ["Device On", "Volume", "LP Freq"])
        XCTAssertEqual(writes, [[1, -6], [2, 440]])
        XCTAssertEqual(missing, ["Gone"])
    }
}
