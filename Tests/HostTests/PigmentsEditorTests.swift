import AppKit
import MK3Kit
import PadKit
import PanelKit
import PigmentsKit
import XCTest
@testable import ControlLink
@testable import MK3LiveHost

// MARK: - Fixtures

enum Fixture {
    static let root = repositoryRoot

    /// The catalog is loaded by path: `PigmentsCatalog.bundled()` can be nil when the tests run from the repo root.
    static func catalog() throws -> PigmentsCatalog {
        try PigmentsCatalog(url: root.appendingPathComponent("mac/PigmentsKit/Resources/catalog.json"))
    }

    static func state() throws -> Data {
        try Data(contentsOf: root.appendingPathComponent("Tests/PigmentsKitTests/Fixtures/small-7.0.state"))
    }
}

/// A Pigments backend that never touches Live, the User Library or Application Support.
final class FakeBackend: PigmentsEditorBackend {
    let catalog: PigmentsCatalog?
    let store: PigmentsStateStore
    var structuralEditsAllowed = true
    var installedVersion: String? = "7.0.1.6772"
    var initData: Data?
    var wavetables = ["Basic", "Glass", "Voices"]
    var scratchCalls = [(archive: Data, boost: Set<String>)]()
    var saved = [(name: String, archive: Data, macros: [String], types: [String])]()
    var samples = ["Factory/Classic Samples/Vocal/Female Uuh.wav", "Factory/Drums/Kick.wav", "Factory/Loops/Kick.wav"]
    var rackPresets = [String: PigmentsPreset]()
    var scratchResult: Result<Void, Error> = .success(())

    struct Failure: Error {}

    init(catalog: PigmentsCatalog, directory: URL, initData: Data?) {
        self.catalog = catalog
        self.store = PigmentsStateStore(directory: directory)
        self.initData = initData
    }

    func writeScratch(archive: Data, libraryRoot: URL, boost: Set<String>,
                      completion: @escaping (Result<(parts: [String], id: String, window: PigmentsWindow), Error>) -> Void) {
        scratchCalls.append((archive, boost))
        if case .failure(let error) = scratchResult { completion(.failure(error)); return }
        guard let catalog, let parsed = try? PigmentsArchive(data: archive) else { completion(.failure(Failure())); return }
        let window = WindowCompiler.compile(structure: PigmentsStructure(archive: parsed, catalog: catalog), catalog: catalog, boost: boost)
        store.saveWindow(window, boost: boost, id: PigmentsID.make(archive: archive))
        let name = scratchCalls.count % 2 == 1 ? "MK3 Pigments A.adg" : "MK3 Pigments B.adg"
        completion(.success((["Presets", "Instruments", "MK3Live Pigments", "_Scratch", name], PigmentsID.make(archive: archive), window)))
    }

    func archive(for preset: PigmentsPreset) throws -> Data { throw Failure() }
    func preset(matchingRackName name: String) -> PigmentsPreset? { rackPresets[name] }
    func initArchive(engineType: String) -> Data? { initData }

    var stateIndexReady: Bool { true }
    func saveUserPatch(name: String, archive: Data, macroNames: [String], types: [String], boost: Set<String>,
                       libraryRoot: URL) throws -> [String] {
        saved.append((name, archive, macroNames, types))
        return ["Presets", "Instruments", "MK3Live Pigments", name + ".adg"]
    }

    func wavetableNames() -> [String] { wavetables }
    func samplePaths() -> [String] { samples }
}

/// An editor wired to a fake backend and a fake Live: commands are recorded, time and the scheduler are manual and reads are
/// answered from `live`.
final class Rig {
    enum Kind { case mk3, noID, mismatch }

    let temp: URL
    let catalog: PigmentsCatalog
    let backend: FakeBackend
    let editor: PigmentsEditor
    let data: Data
    let archive: PigmentsArchive
    let structure: PigmentsStructure
    /// The window the MK3 wrote for the state, which is also how Live orders its parameters.
    let window: PigmentsWindow
    var device: PigmentsDevice
    var sent = [(action: String, fields: [String: Any])]()
    var scheduled = [(delay: TimeInterval, work: () -> Void)]()
    var clock = Date(timeIntervalSince1970: 1_000_000)
    var live = [Int: Double]()
    var randomValue = 0.5
    private var answered = 0

    init(_ kind: Kind = .mk3, editor existing: PigmentsEditor? = nil, automated: Bool = false, nested: Bool = false,
         scope: String = "device", initData: Bool = true) throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("pigments-editor-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        catalog = try Fixture.catalog()
        data = try Fixture.state()
        archive = try PigmentsArchive(data: data)
        structure = PigmentsStructure(archive: archive, catalog: catalog)
        window = WindowCompiler.compile(structure: structure, catalog: catalog)
        backend = FakeBackend(catalog: catalog, directory: temp.appendingPathComponent("state"), initData: initData ? data : nil)
        let id = backend.store.save(data)
        editor = existing ?? PigmentsEditor()
        editor.backend = backend

        let macros = structure.macroNames
        func name(_ param: CatalogParam) -> String {
            if let n = param.name.range(of: #"^Macro [1-4]$"#, options: .regularExpression) != nil ? Int(param.name.suffix(1)) : nil,
               macros.indices.contains(n - 1) { return macros[n - 1] }
            return String(param.name.prefix(32))
        }
        switch kind {
        case .mk3:
            device = PigmentsDevice(id: id, chain: PigmentsID.chainName(id: id), rack: "Warm Pad", track: "Lead", nested: nested,
                                    count: window.params.count + 1, names: window.params.map(name), automated: automated, scope: scope)
        case .noID:
            let plain = WindowCompiler.defaultWindow(catalog: catalog)
            device = PigmentsDevice(id: nil, chain: "", rack: "Someone's Pigments", track: "Lead", nested: nested,
                                    count: plain.params.count + 1, names: plain.params.map { String($0.name.prefix(32)) },
                                    automated: automated, scope: scope)
        case .mismatch:
            // Another layout: Live's own configuration, say, with the parameters in a different order.
            let names = Array(window.params.map(name).reversed())
            device = PigmentsDevice(id: id, chain: PigmentsID.chainName(id: id), rack: "Warm Pad", track: "Lead", nested: nested,
                                    count: window.params.count + 1, names: names, automated: automated, scope: scope)
        }
        // What Live reports for each parameter: the archive's value, or the middle.
        let source = kind == .noID ? WindowCompiler.defaultWindow(catalog: catalog) : window
        for (i, param) in source.params.enumerated() {
            live[i + 1] = param.key.flatMap { archive.double($0) } ?? 0.5
        }
        editor.libraryRoot = temp.appendingPathComponent("User Library")
        editor.send = { [unowned self] action, fields in self.sent.append((action, fields)) }
        editor.schedule = { [unowned self] delay, work in self.scheduled.append((delay, work)) }
        editor.now = { [unowned self] in self.clock }
        editor.random = { [unowned self] in self.randomValue }
        editor.datestamp = { "2026-12-08" }
    }

    deinit { try? FileManager.default.removeItem(at: temp) }

    /// Live reports the device and answers the baseline read.
    func bind() {
        editor.receive(device: device)
        pump()
    }

    /// Answers every `pigments.read` Live has been sent.
    func pump() {
        while answered < sent.count {
            let command = sent[answered]
            answered += 1
            guard command.action == "pigments.read", let token = command.fields["token"] as? Int,
                  let start = command.fields["start"] as? Int, let count = command.fields["count"] as? Int else { continue }
            let values = (start..<(start + count)).compactMap { live[$0] }
            editor.receive(device: device, read: PigmentsReadResult(token: token, start: start, values: values))
        }
    }

    func commands(_ action: String) -> [[String: Any]] { sent.filter { $0.action == action }.map(\.fields) }
    func forget() { sent.removeAll(); answered = 0 }

    var view: SoundEditorView { editor.view(rows: []) }

    func go(to section: String, subpage: Int = 0) {
        let at = editor.sections.firstIndex { $0.id == section } ?? 0
        editor.stepSection(at - editor.sectionIndex)
        if subpage > 0 { editor.selectSubpage(subpage) }
    }

    func locate(index: Int) -> (section: String, subpage: Int, knob: Int)? {
        for section in editor.sections {
            for (p, page) in section.subpages.enumerated() {
                for (k, slot) in page.slots.enumerated() where slot?.liveIndex == index { return (section.id, p, k) }
            }
        }
        return nil
    }

    /// Navigates to the knob that drives `index` and touches it, so it becomes the mod assign target.
    @discardableResult
    func touch(index: Int, erase: Bool = false) -> KnobTouch? {
        guard let spot = locate(index: index) else { return nil }
        go(to: spot.section)
        editor.selectSubpage(spot.subpage)
        return editor.knobTouched(spot.knob, erase: erase)
    }

    func index(ofParamNamed name: String, in section: String) -> Int? {
        editor.sections.first { $0.id == section }?.subpages.flatMap(\.slots).compactMap { $0?.liveIndex }
            .first { window.params[$0 - 1].name == name }
    }

    func destinationToken(for index: Int) -> String? {
        let id = window.params[index - 1].id
        return catalog.modDestinations.first { $0.paramId == id }?.token
    }

    func fire(upTo delay: TimeInterval) {
        let due = scheduled.filter { $0.delay <= delay }
        scheduled.removeAll { $0.delay <= delay }
        for item in due { item.work() }
    }

    func status(_ token: Int, _ state: String, _ message: String = "") {
        editor.receive(device: device, rebuild: PigmentsRebuildStatus(token: token, status: state, message: message))
    }

    func written(_ call: Int = 0) throws -> PigmentsArchive {
        try PigmentsArchive(data: try XCTUnwrap(backend.scratchCalls.indices.contains(call) ? backend.scratchCalls[call].archive : nil))
    }
}

func decodePage(_ json: String) throws -> ControlPage {
    try JSONDecoder().decode(ControlPage.self, from: Data(json.utf8))
}

// MARK: - Tests

final class PigmentsEditorTests: XCTestCase {
    // MARK: Window resolution

    func testStateIDResolvesToTheCompiledWindowAndSendsItsFirstBank() throws {
        let rig = try Rig()
        XCTAssertFalse(rig.editor.isActive)
        rig.bind()
        XCTAssertTrue(rig.editor.isActive)
        XCTAssertTrue(rig.editor.hasMK3State)
        XCTAssertEqual(rig.editor.sections.map(\.id), rig.window.sections.map(\.id))
        XCTAssertEqual(rig.editor.macroNames(), ["Brightness", "Timbre", "Time", "FX"])
        XCTAssertEqual(rig.editor.sectionID, rig.window.sections.first?.id)

        let bank = try XCTUnwrap(rig.commands("pigments.bank").last)
        XCTAssertEqual(bank["scope"] as? String, "device")
        let first = try XCTUnwrap(rig.editor.currentSubpage)
        let expected = first.slots.map { $0?.liveIndex }
        let indices = try XCTUnwrap(bank["indices"] as? [Any])
        XCTAssertEqual(indices.count, 8)
        XCTAssertEqual(indices.map { $0 as? Int }, expected)
        XCTAssertEqual(bank["title"] as? String, first.title)
    }

    func testDeviceWithoutAnIDMapsTheDefaultWindowOntoLivesNames() throws {
        let rig = try Rig(.noID)
        rig.bind()
        XCTAssertTrue(rig.editor.isActive)
        XCTAssertFalse(rig.editor.hasMK3State)
        XCTAssertEqual(rig.editor.binding?.window.params.count, 128)
        XCTAssertEqual(rig.view.buttonLabels[7], "Make editable")
        XCTAssertEqual(rig.view.footer, "No saved state for this Pigments")
        // Every live slot carries an index Live actually has.
        let indices = rig.editor.sections.flatMap { $0.subpages.flatMap { $0.slots.compactMap { $0?.liveIndex } } }
        XCTAssertFalse(indices.isEmpty)
        XCTAssertTrue(indices.allSatisfy { (1...128).contains($0) })
    }

    func testNamesLiveDoesNotHaveBecomeHiddenSlots() throws {
        let rig = try Rig(.noID)
        rig.device.names = rig.device.names.map { $0 == "F1 Cutoff" ? "Something else" : $0 }
        rig.bind()
        XCTAssertTrue(rig.editor.isActive)
        let hidden = rig.editor.sections.flatMap { $0.subpages.flatMap { $0.slots.compactMap { slot -> CatalogParam? in
            if case .hidden(let param)? = slot { return param }
            return nil
        } } }
        XCTAssertTrue(hidden.contains { $0.name == "F1 Cutoff" }, "the missing parameter is a hidden slot")
        XCTAssertTrue(rig.editor.sections.contains { $0.hiddenCount > 0 })
    }

    func testLayoutMismatchFallsBackToTheDefaultLayout() throws {
        let rig = try Rig(.mismatch)
        rig.bind()
        XCTAssertTrue(rig.editor.isActive)
        XCTAssertFalse(rig.editor.hasMK3State, "a state whose layout doesn't match isn't trusted")
        XCTAssertTrue(rig.view.footer.contains("Layout doesn't match"), rig.view.footer)
        XCTAssertEqual(rig.editor.macroNames()?.count, 4)
    }

    func testLiveNamesThatDifferFromTheCatalogStillMatchTheLayout() throws {
        // Measured in Live 12.4 with Pigments 7.0.1: the VST3 names a few parameters differently from Pigments' files.
        XCTAssertEqual(PigmentsEditor.liveName("Env VCA Attack"), "Env Amp Attack")
        XCTAssertEqual(PigmentsEditor.liveName("Voice Send Level"), "Aux Send Volume")
        XCTAssertEqual(PigmentsEditor.liveName("Bus Send Volume"), "Aux Return Volume")
        XCTAssertEqual(PigmentsEditor.liveName("FX Bus Send Bypass"), "Aux Bus Bypass")
        XCTAssertEqual(PigmentsEditor.liveName("Wavetable 1 Sync Source"), "Wavetable 1 Retrig Source")
        let rig = try Rig()
        let names = rig.window.params.map { PigmentsEditor.liveName($0.name) }
        let live = PigmentsDevice(id: "x", count: names.count + 1, names: names)
        XCTAssertTrue(PigmentsEditor.layoutMatches(rig.window, device: live))
        // A few unknown renames are tolerated; a different layout is not.
        var renamed = rig.window.params.map { String($0.name.prefix(32)) }
        for i in stride(from: 10, to: 20, by: 2) { renamed[i] = "Something else \(i)" }
        XCTAssertTrue(PigmentsEditor.layoutMatches(rig.window, device: PigmentsDevice(id: "x", count: renamed.count + 1, names: renamed)))
        let shuffled = Array(renamed.reversed())
        XCTAssertFalse(PigmentsEditor.layoutMatches(rig.window, device: PigmentsDevice(id: "x", count: shuffled.count + 1, names: shuffled)))
        XCTAssertFalse(PigmentsEditor.layoutMatches(rig.window, device: PigmentsDevice(id: "x", count: names.count, names: Array(names.dropLast()))))
    }

    func testSoundScopeSendsTheGlobalMacroBankAndDoesNotTakeOverTheKnobs() throws {
        let rig = try Rig(scope: "sound")
        rig.bind()
        XCTAssertFalse(rig.editor.isActive, "only the Device page shows the editor")
        let bank = try XCTUnwrap(rig.commands("pigments.bank").last)
        XCTAssertEqual(bank["scope"] as? String, "sound")
        XCTAssertEqual(bank["title"] as? String, "Macros")
        let global = try XCTUnwrap(rig.window.section("global")?.subpages.first)
        XCTAssertEqual((bank["indices"] as? [Any])?.map { $0 as? Int }, global.slots.map { $0?.liveIndex })
        XCTAssertEqual(rig.editor.macroNames(), ["Brightness", "Timbre", "Time", "FX"])
    }

    func testLeavingRestoresTheNormalBanksAndComingBackKeepsStagedEdits() throws {
        let rig = try Rig()
        rig.bind()
        rig.go(to: "engine1")
        rig.editor.d8(shift: false)
        XCTAssertTrue(rig.editor.menuOpen)
        rig.editor.menuMove(1)
        rig.editor.menuPush()
        XCTAssertEqual(rig.editor.staged.bypass.count, 1)

        rig.forget()
        rig.editor.receive(device: nil)
        let restore = try XCTUnwrap(rig.commands("pigments.bank").last)
        XCTAssertEqual((restore["indices"] as? [Any])?.count, 0)
        XCTAssertFalse(rig.editor.isActive)

        rig.editor.receive(device: rig.device)
        XCTAssertEqual(rig.editor.staged.bypass.count, 1, "Mixer and back doesn't lose the staged edits")
        XCTAssertEqual(try XCTUnwrap(rig.commands("pigments.bank").last)["scope"] as? String, "device")
    }

    func testADroppedBankIsSentAgain() throws {
        let rig = try Rig()
        rig.bind()
        let title = try XCTUnwrap(rig.editor.currentSubpage?.title)
        let before = rig.commands("pigments.bank").count
        rig.clock.addTimeInterval(2)
        rig.editor.receive(page: try decodePage(#"{"mode":"Device","generation":3,"banks":["\#(String(title.prefix(14)))"],"rows":[]}"#))
        XCTAssertEqual(rig.commands("pigments.bank").count, before, "Live still has the bank")
        rig.editor.receive(page: try decodePage(#"{"mode":"Device","generation":4,"banks":["Bank 1","Bank 2"],"rows":[]}"#))
        XCTAssertEqual(rig.commands("pigments.bank").count, before + 1, "Live dropped it")
    }

    // MARK: Navigation

    func testNavigationFollowsTheSelectedPigments() throws {
        let rig = try Rig()
        rig.bind()
        rig.go(to: "engine1")
        rig.editor.selectSubpage(2)
        rig.editor.stepSection(1)
        let remembered = rig.editor.sectionID
        var second = rig.device
        second.track += " lead"
        rig.editor.receive(device: second)
        XCTAssertEqual(rig.editor.sectionID, "engine1")
        XCTAssertEqual(rig.editor.subpageIndex, 0)
        rig.editor.receive(device: rig.device)
        XCTAssertEqual(rig.editor.sectionID, remembered)
        rig.editor.stepSection(-1)
        XCTAssertEqual(rig.editor.subpageIndex, 2)
    }

    func testApplyKeepsTheEditorsPlace() throws {
        let rig = try Rig()
        rig.bind()
        rig.go(to: "engine1")
        rig.editor.selectSubpage(2)
        rig.editor.stepSection(1)
        let remembered = rig.editor.sectionID
        let subpage = rig.editor.subpageIndex
        // A rebuild gives the state a new id, and the MK3 Rack's chain is named after it.
        var rebuilt = rig.device
        let newID = "0123456789ab"
        rebuilt.id = newID
        rebuilt.chain = PigmentsID.chainName(id: newID)
        rig.editor.receive(device: rebuilt)
        XCTAssertEqual(rig.editor.sectionID, remembered)
        XCTAssertEqual(rig.editor.subpageIndex, subpage)
    }

    func testSectionsStepAndClamp() throws {
        let rig = try Rig()
        rig.bind()
        let ids = rig.editor.sections.map(\.id)
        XCTAssertEqual(rig.editor.sectionID, ids[0])
        rig.editor.stepSection(1)
        XCTAssertEqual(rig.editor.sectionID, ids[1])
        rig.editor.stepSection(-5)
        XCTAssertEqual(rig.editor.sectionID, ids[0])
        rig.editor.stepSection(ids.count + 10)
        XCTAssertEqual(rig.editor.sectionID, ids.last)
        XCTAssertEqual(rig.view.sectionDetail.hasPrefix("\(ids.count) of \(ids.count)"), true)
    }

    func testGroupsJumpToTheFirstSectionOfTheNextGroup() throws {
        let rig = try Rig()
        rig.bind()
        let order = ["Synth", "Modulators", "FX", "Global"]
        XCTAssertEqual(rig.view.groups, order)
        for (n, group) in order.enumerated() {
            let first = try XCTUnwrap(rig.editor.sections.first { $0.group == group })
            if n > 0 { rig.editor.stepGroup(1) }
            XCTAssertEqual(rig.editor.sectionID, first.id, group)
            XCTAssertEqual(rig.view.activeGroup, n)
        }
        rig.editor.stepGroup(1)
        XCTAssertEqual(rig.view.activeGroup, 3, "no group after the last")
        rig.editor.stepGroup(-1)
        XCTAssertEqual(rig.view.activeGroup, 2)
    }

    func testEachSubpageSendsItsOwnBankIndices() throws {
        let rig = try Rig()
        rig.bind()
        rig.go(to: "engine1")
        let section = try XCTUnwrap(rig.editor.currentSection)
        XCTAssertGreaterThan(section.subpages.count, 2)
        for (i, page) in section.subpages.enumerated() {
            rig.editor.selectSubpage(i)
            let bank = try XCTUnwrap(rig.commands("pigments.bank").last)
            XCTAssertEqual((bank["indices"] as? [Any])?.map { $0 as? Int }, page.slots.map { $0?.liveIndex }, "subpage \(i)")
            XCTAssertEqual(bank["title"] as? String, page.title)
            XCTAssertEqual(rig.view.activeButton, i)
        }
        let count = rig.commands("pigments.bank").count
        rig.editor.selectSubpage(section.subpages.count + 3)
        XCTAssertEqual(rig.commands("pigments.bank").count, count, "a button past the last sub-page does nothing")
        // Each section remembers its own sub-page.
        rig.editor.selectSubpage(2)
        rig.editor.stepSection(1)
        rig.editor.stepSection(-1)
        XCTAssertEqual(rig.editor.subpageIndex, 2)
    }

    func testButtonLabelsShowSubpagesAndD8() throws {
        let rig = try Rig()
        rig.bind()
        rig.go(to: "engine1")
        let section = try XCTUnwrap(rig.editor.currentSection)
        let labels = rig.view.buttonLabels
        XCTAssertEqual(labels.count, 8)
        for i in 0..<7 { XCTAssertEqual(labels[i], section.subpages.indices.contains(i) ? section.subpages[i].title : "") }
        XCTAssertEqual(labels[7], "Structure")
    }

    // MARK: Hidden slots

    func testTouchingAHiddenSlotShowsTheFooterAndD8BoostsTheSection() throws {
        let rig = try Rig()
        rig.bind()
        rig.go(to: "engine2")
        let section = try XCTUnwrap(rig.editor.currentSection)
        XCTAssertGreaterThan(section.hiddenCount, 0)
        var found: (page: Int, knob: Int)?
        for (p, page) in section.subpages.enumerated() {
            for (k, slot) in page.slots.enumerated() {
                if case .hidden? = slot, found == nil { found = (p, k) }
            }
        }
        let spot = try XCTUnwrap(found)
        rig.editor.selectSubpage(spot.page)
        XCTAssertEqual(rig.editor.knobTouched(spot.knob, erase: false), .handled)
        XCTAssertEqual(rig.view.footer, "Not in Pigments’ window")
        XCTAssertTrue(rig.view.footerWarning)
        XCTAssertEqual(rig.view.tiles[spot.knob].state, .hidden)
        XCTAssertTrue(rig.editor.staged.isEmpty)

        // SHIFT+D8 drops the wish to add it, so it doesn't stick to later edits.
        rig.clock.addTimeInterval(5)
        rig.editor.d8(shift: true)
        rig.clock.addTimeInterval(5)
        XCTAssertNotEqual(rig.view.footer, "Not in Pigments’ window")
        XCTAssertEqual(rig.editor.knobTouched(spot.knob, erase: false), .handled)

        rig.forget()
        rig.clock.addTimeInterval(5)
        pressApply(rig)
        XCTAssertTrue(rig.editor.rebuildInFlight)
        rig.pump()
        XCTAssertEqual(rig.backend.scratchCalls.count, 1)
        XCTAssertTrue(rig.backend.scratchCalls[0].boost.contains("engine2"))
        let rebuild = try XCTUnwrap(rig.commands("pigments.rebuild").first)
        XCTAssertEqual(rebuild["replaceId"] as? String, rig.device.id)
        // The boost is remembered next to the state: a recompiled window needs it to match Live.
        let sidecar = rig.backend.store.directory.appendingPathComponent("\(PigmentsID.make(archive: rig.backend.scratchCalls[0].archive)).boost.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: sidecar.path))
    }

    // MARK: Staged edits

    /// D8 opens the Structure menu; its first row commits ("Apply N changes" / "Add … to window").
    private func pressApply(_ rig: Rig, file: StaticString = #filePath, line: UInt = #line) {
        rig.editor.d8(shift: false)
        guard rig.editor.menuOpen else { return }
        let first = rig.view.menuRows.first?.title ?? ""
        XCTAssertTrue(first.hasPrefix("Apply") || first.hasPrefix("Add "), "first row is \(first)", file: file, line: line)
        rig.editor.menuPush()
    }

    private func openMenu(_ rig: Rig, section: String) {
        rig.go(to: section)
        rig.editor.d8(shift: false)
    }

    /// Moves the structure menu to the row titled `title`.
    private func selectRow(_ rig: Rig, _ title: String, file: StaticString = #filePath, line: UInt = #line) {
        let rows = rig.view.menuRows
        guard let at = rows.firstIndex(where: { $0.title == title }), let current = rows.firstIndex(where: { $0.selected }) else {
            return XCTFail("no menu row \(title) in \(rows.map(\.title))", file: file, line: line)
        }
        rig.editor.menuMove(at - current)
    }

    func testMenuStagesTypesAndWavetablesAndTheirOriginalValueUnstages() throws {
        let rig = try Rig()
        rig.bind()
        openMenu(rig, section: "engine1")
        XCTAssertTrue(rig.editor.menuOpen)
        XCTAssertEqual(rig.view.menuRows.first?.title, "Engine type")
        XCTAssertFalse(rig.view.menuRows.contains { $0.title == "Wavetable" }, "the wavetable only exists on a Wavetable engine")

        rig.editor.menuPush()
        let options = rig.view.menuRows.map(\.title)
        XCTAssertTrue(options.contains("Wavetable"), "\(options)")
        let wavetable = try XCTUnwrap(options.firstIndex(of: "Wavetable"))
        let current = try XCTUnwrap(rig.view.menuRows.firstIndex { $0.selected })
        rig.editor.menuMove(wavetable - current)
        rig.editor.menuPush()
        XCTAssertEqual(rig.editor.staged.types["Engine1_ModuleType"], "Wavetable")
        XCTAssertEqual(rig.view.buttonLabels[7], "Close", "the menu is open")
        XCTAssertTrue(rig.view.menuRows.contains { $0.title == "Wavetable" }, "now the wavetable can be chosen")

        selectRow(rig, "Wavetable")
        rig.editor.menuPush()
        let tables = rig.view.menuRows.map(\.title)
        XCTAssertEqual(tables, rig.backend.wavetables)
        rig.editor.menuMove(1)
        rig.editor.menuPush()
        XCTAssertEqual(rig.editor.staged.wavetables[1], "Glass")

        // Choosing the original type again drops the staged change.
        selectRow(rig, "Engine type")
        rig.editor.menuPush()
        let original = try XCTUnwrap(rig.structure.engineType(1))
        let at = try XCTUnwrap(rig.view.menuRows.firstIndex { $0.title == original })
        let now = try XCTUnwrap(rig.view.menuRows.firstIndex { $0.selected })
        rig.editor.menuMove(at - now)
        rig.editor.menuPush()
        XCTAssertNil(rig.editor.staged.types["Engine1_ModuleType"])
    }

    func testStagedTypeBypassWavetableAndRoutesLandInTheArchiveByCatalogKey() throws {
        let rig = try Rig()
        rig.bind()
        openMenu(rig, section: "engine1")
        // Engine 1 to Wavetable.
        rig.editor.menuPush()
        let options = rig.view.menuRows.map(\.title)
        rig.editor.menuMove(try XCTUnwrap(options.firstIndex(of: "Wavetable")) - (try XCTUnwrap(rig.view.menuRows.firstIndex { $0.selected })))
        rig.editor.menuPush()
        // Its wavetable.
        selectRow(rig, "Wavetable")
        rig.editor.menuPush()
        rig.editor.menuMove(1)
        rig.editor.menuPush()
        // Bypass the engine.
        selectRow(rig, "Engine 1")
        rig.editor.menuPush()
        XCTAssertEqual(rig.editor.staged.bypass["Engine1_Bypass"], true)
        rig.editor.closeMenu()

        // A new route (Macro 1 to Engine 1's first knob) at the default depth.
        let coarse = try XCTUnwrap(rig.index(ofParamNamed: "Coarse", in: "engine1"))
        let token = try XCTUnwrap(rig.destinationToken(for: coarse))
        rig.editor.setModAssign(true)
        XCTAssertEqual(rig.touch(index: coarse), .handled)
        XCTAssertTrue(rig.editor.modPad(printed: 0, erase: false, page: 0))
        rig.editor.setModAssign(false)
        let added = PigmentsRouteID(destination: token, source: "Macro 1")
        XCTAssertEqual(try XCTUnwrap(rig.editor.staged.routeAdds[added]), 0.75, accuracy: 1e-9, "+50% depth is stored as 0.75")

        // Remove an existing one and change another.
        let route = try XCTUnwrap(rig.structure.routes.first { $0.destination == "Engine1 Volume" })
        let volume = try XCTUnwrap(rig.window.params.firstIndex { param in
            rig.catalog.modDestinations.first { $0.token == route.destination }?.paramId == param.id
        }.map { $0 + 1 })
        rig.editor.setModAssign(true)
        XCTAssertEqual(rig.touch(index: volume), .handled)
        let existing = PigmentsRouteID(destination: route.destination, source: route.source)
        let sourcePad = try XCTUnwrap(PigmentsEditor.sourcePages[0].firstIndex(of: route.source))
        XCTAssertTrue(rig.editor.modPad(printed: sourcePad, erase: true, page: 0))
        XCTAssertTrue(rig.editor.staged.routeRemovals.contains(existing))
        rig.editor.setModAssign(false)
        XCTAssertEqual(rig.editor.staged.count, 5)

        rig.live[coarse] = 0.8125
        rig.forget()
        pressApply(rig)
        rig.pump()
        XCTAssertEqual(rig.backend.scratchCalls.count, 1)
        let result = try rig.written()
        let expectedType = try XCTUnwrap(rig.structure.archiveValue(forType: "Wavetable", kind: .engine, catalog: rig.catalog))
        XCTAssertEqual(try XCTUnwrap(result.double("Engine1_ModuleType")), expectedType, accuracy: 1e-6)
        XCTAssertEqual(result.value("Engine1_WavetablePresetName"), "Glass")
        XCTAssertEqual(try XCTUnwrap(result.double("Engine1_Bypass")), 1, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(result.double(added.key)), 0.75, accuracy: 1e-6)
        XCTAssertNil(result.double(existing.key), "the removed route is gone from the archive")
        let key = try XCTUnwrap(rig.window.params[coarse - 1].key)
        XCTAssertEqual(try XCTUnwrap(result.double(key)), 0.8125, accuracy: 1e-6, "values are read back from Live")
    }

    func testTurningTheKnobInModAssignSetsTheAmountOfTheLastTappedRoute() throws {
        let rig = try Rig()
        rig.bind()
        let route = try XCTUnwrap(rig.structure.routes.first { $0.destination == "Engine1 Volume" && $0.source == "Macro 2" })
        let volume = try XCTUnwrap(rig.window.params.firstIndex { param in
            rig.catalog.modDestinations.first { $0.token == route.destination }?.paramId == param.id
        }.map { $0 + 1 })
        let spot = try XCTUnwrap(rig.locate(index: volume))
        rig.editor.setModAssign(true)
        rig.touch(index: volume)
        XCTAssertTrue(rig.editor.modPad(printed: 1, erase: false, page: 0))
        XCTAssertTrue(rig.editor.staged.routeAdds.isEmpty, "an existing route is selected, not added again")
        XCTAssertTrue(rig.editor.knobTurned(spot.knob, delta: 10, span: 127, fine: false))
        let id = PigmentsRouteID(destination: route.destination, source: route.source)
        let depth = (route.amount - 0.5) * 2 + 0.10
        XCTAssertEqual(try XCTUnwrap(rig.editor.staged.routeEdits[id]), 0.5 + depth / 2, accuracy: 1e-6)
        XCTAssertTrue(rig.editor.view(rows: [], shift: false).modRoutes.contains("Macro 2"))
        // Fine adjustment is a quarter of a step.
        XCTAssertTrue(rig.editor.knobTurned(spot.knob, delta: 10, span: 127, fine: true))
        XCTAssertEqual(try XCTUnwrap(rig.editor.staged.routeEdits[id]), 0.5 + (depth + 0.025) / 2, accuracy: 1e-6)
        // Amounts never leave -100%...+100%.
        for _ in 0..<40 { _ = rig.editor.knobTurned(spot.knob, delta: 127, span: 127, fine: false) }
        XCTAssertEqual(try XCTUnwrap(rig.editor.staged.routeEdits[id]), 1.0, accuracy: 1e-9)
        XCTAssertEqual(PigmentsEditor.amountText(1.0), "+100%")
        XCTAssertEqual(PigmentsEditor.amountText(0.5), "+0%")
        XCTAssertEqual(PigmentsEditor.amountText(0.0), "-100%")
    }

    func testDiscardDropsEveryStagedEdit() throws {
        let rig = try Rig()
        rig.bind()
        openMenu(rig, section: "engine1")
        rig.editor.menuMove(1)
        rig.editor.menuPush()
        XCTAssertFalse(rig.editor.staged.isEmpty)
        XCTAssertEqual(rig.view.buttonLabels[7], "Close")
        rig.editor.closeMenu()
        XCTAssertEqual(rig.view.buttonLabels[7], "Structure", "D8 still reaches the menu with an edit staged")
        XCTAssertTrue(rig.view.footer.hasSuffix("not applied"), rig.view.footer)
        rig.editor.d8(shift: false)
        XCTAssertTrue(rig.editor.menuOpen)
        XCTAssertEqual(rig.view.menuRows.first?.title, "Apply 1 change")
        XCTAssertTrue(rig.view.menuRows.contains { $0.title == "Engine type" }, "a second structural edit can be staged")
        rig.editor.closeMenu()
        rig.editor.d8(shift: true)
        XCTAssertTrue(rig.editor.staged.isEmpty)
        XCTAssertEqual(rig.view.buttonLabels[7], "Structure")
    }

    // MARK: Apply

    func testManagedLayoutSurvivesCompactSnapshotsAndAlternateBoosts() throws {
        let rig = try Rig()
        var device = rig.device
        device.layout = "confirmed-layout"
        let other = WindowCompiler.compile(structure: PigmentsStructure(archive: rig.archive, catalog: rig.catalog),
                                           catalog: rig.catalog, boost: ["engine2"])
        let id = try XCTUnwrap(device.id)
        rig.backend.store.saveWindow(rig.window, boost: [], id: id)
        rig.backend.store.saveWindow(other, boost: ["engine2"], id: id)
        rig.editor.receive(device: device)
        XCTAssertEqual(rig.editor.binding?.window, rig.window)
        XCTAssertEqual(rig.commands("pigments.bank").last?["knownLayout"] as? String, device.layout)
        device.names = []
        rig.editor.receive(device: device)
        XCTAssertEqual(rig.editor.device?.names, rig.device.names)
        XCTAssertEqual(rig.editor.binding?.window, rig.window)
    }

    func testApplyReadsOneWindowAndRebuildsWithTheStateIDAndRackName() throws {
        let rig = try Rig()
        rig.bind()
        XCTAssertEqual(rig.commands("pigments.read").map { $0["start"] as? Int }, [1], "the baseline is read at load")
        XCTAssertTrue(rig.commands("pigments.read").allSatisfy { $0["count"] as? Int == 128 })
        XCTAssertTrue(rig.commands("pigments.read").allSatisfy { $0["deviceId"] as? String == rig.device.id }, "reads name their device")
        openMenu(rig, section: "engine1")
        rig.editor.menuMove(1)
        rig.editor.menuPush()
        rig.editor.closeMenu()
        rig.forget()

        pressApply(rig)
        XCTAssertTrue(rig.editor.rebuildInFlight)
        XCTAssertEqual(rig.commands("pigments.read").count, 1)
        rig.pump()
        let reads = rig.commands("pigments.read")
        XCTAssertEqual(reads.map { $0["start"] as? Int }, [1])
        XCTAssertTrue(reads.allSatisfy { ($0["count"] as? Int ?? 99) <= 128 })
        XCTAssertEqual(Set(reads.compactMap { $0["token"] as? Int }).count, 1, "one token per window")

        let rebuilds = rig.commands("pigments.rebuild")
        XCTAssertEqual(rebuilds.count, 1)
        let rebuild = try XCTUnwrap(rebuilds.first)
        let token = try XCTUnwrap(rebuild["token"] as? Int)
        XCTAssertEqual(rebuild["rackName"] as? String, "Warm Pad")
        XCTAssertEqual(rebuild["replaceId"] as? String, rig.device.id)
        XCTAssertEqual((rebuild["parts"] as? [String])?.last, "MK3 Pigments A.adg")
        XCTAssertEqual(rig.backend.scratchCalls.count, 1)
        XCTAssertTrue(rig.view.footer.contains("edits in Pigments’ window aren’t kept"), rig.view.footer)
        XCTAssertEqual(rig.view.buttonLabels[7], "Working…")

        // In flight: another D8 neither reads nor rebuilds again.
        rig.forget()
        rig.editor.d8(shift: false)
        XCTAssertTrue(rig.sent.isEmpty)
        XCTAssertEqual(rig.backend.scratchCalls.count, 1)

        rig.status(token, "pending")
        XCTAssertTrue(rig.editor.rebuildInFlight)
        rig.status(token, "done", "Applied")
        XCTAssertFalse(rig.editor.rebuildInFlight)
        XCTAssertTrue(rig.editor.staged.isEmpty)
        XCTAssertEqual(rig.view.footer, "Applied")
    }

    func testLosingFocusCancelsQueuedReadsAndRestartsInterruptedBaseline() throws {
        let rig = try Rig()
        rig.editor.receive(device: rig.device)
        rig.editor.readAll { _ in XCTFail("Old read escaped cancellation") }
        let token = try XCTUnwrap(rig.commands("pigments.read").first?["token"] as? Int)
        rig.editor.receive(device: nil)
        rig.editor.receive(device: nil, read: PigmentsReadResult(token: token, start: 1, values: []))
        rig.fire(upTo: 5)
        XCTAssertEqual(rig.commands("pigments.read").count, 1)
        rig.bind()
        XCTAssertEqual(rig.commands("pigments.read").count, 2)
        XCTAssertTrue(rig.commands("pigments.read").allSatisfy { $0["deviceId"] as? String == rig.device.id })
    }

    func testSecondRebuildCanBeCancelledDuringItsReadAfterAnyTerminalResult() throws {
        for outcome in ["done", "failed", "error", "timeout"] {
            let rig = try Rig()
            rig.bind()
            func stage() {
                openMenu(rig, section: "engine1")
                rig.editor.menuMove(1)
                rig.editor.menuPush()
                rig.editor.closeMenu()
            }
            stage()
            pressApply(rig)
            rig.pump()
            let fields = try XCTUnwrap(rig.commands("pigments.rebuild").first)
            let token = try XCTUnwrap(fields["token"] as? Int)
            switch outcome {
            case "timeout": rig.fire(upTo: 60)
            case "error":
                rig.editor.commandResult(CommandResult(action: "pigments.rebuild", ok: false,
                                                       message: "Refused", retry: false, fields: fields))
            default: rig.status(token, outcome)
            }
            XCTAssertFalse(rig.editor.rebuildInFlight)
            if outcome == "done" { stage() }
            pressApply(rig)
            XCTAssertTrue(rig.editor.rebuildInFlight)
            rig.editor.commandResult(CommandResult(action: "pigments.rebuild", ok: false,
                                                   message: "Old error", retry: false, fields: fields))
            XCTAssertTrue(rig.editor.rebuildInFlight, "A late failure must not end the next preparation")
            rig.device.track = "Other"
            rig.bind()
            XCTAssertFalse(rig.editor.rebuildInFlight, outcome)
            XCTAssertEqual(rig.commands("pigments.rebuild").count, 1)
        }
    }

    func testAFailedRebuildReportsLivesMessageAndUnblocks() throws {
        let rig = try Rig()
        rig.bind()
        openMenu(rig, section: "engine1")
        rig.editor.menuMove(1)
        rig.editor.menuPush()
        rig.editor.closeMenu()
        pressApply(rig)
        rig.pump()
        let token = try XCTUnwrap(rig.commands("pigments.rebuild").first?["token"] as? Int)
        rig.status(token, "failed", "Couldn't find the device")
        XCTAssertFalse(rig.editor.rebuildInFlight)
        XCTAssertEqual(rig.view.footer, "Couldn't find the device")
        XCTAssertTrue(rig.view.footerWarning)
        XCTAssertFalse(rig.editor.staged.isEmpty, "the edits are kept to try again")
    }

    func testARetryResultResendsTheSameRebuildAndOtherFailuresStop() throws {
        let rig = try Rig()
        rig.bind()
        openMenu(rig, section: "engine1")
        rig.editor.menuMove(1)
        rig.editor.menuPush()
        rig.editor.closeMenu()
        pressApply(rig)
        rig.pump()
        let first = try XCTUnwrap(rig.commands("pigments.rebuild").first)
        rig.scheduled.removeAll()
        rig.editor.commandResult(CommandResult(action: "pigments.rebuild", ok: false, message: "not indexed", retry: true, fields: first))
        rig.fire(upTo: 1)
        let rebuilds = rig.commands("pigments.rebuild")
        XCTAssertEqual(rebuilds.count, 2)
        XCTAssertEqual(rebuilds[1]["token"] as? Int, first["token"] as? Int)
        XCTAssertTrue(rig.editor.rebuildInFlight)
        rig.editor.commandResult(CommandResult(action: "pigments.rebuild", ok: false, message: "The device is locked", retry: false, fields: first))
        XCTAssertFalse(rig.editor.rebuildInFlight)
        XCTAssertEqual(rig.view.footer, "The device is locked")
    }

    func testIndexRetryCannotFollowFocusToAnotherTrack() throws {
        let rig = try Rig()
        rig.bind()
        openMenu(rig, section: "engine1")
        rig.editor.menuMove(1)
        rig.editor.menuPush()
        rig.editor.closeMenu()
        pressApply(rig)
        rig.pump()
        let fields = try XCTUnwrap(rig.commands("pigments.rebuild").first)
        rig.device.track = "Other"
        rig.bind()
        rig.editor.commandResult(CommandResult(action: "pigments.rebuild", ok: false,
                                               message: "Indexing", retry: true, fields: fields))
        rig.fire(upTo: 1)
        XCTAssertFalse(rig.editor.rebuildInFlight)
        XCTAssertEqual(rig.commands("pigments.rebuild").count, 1)
    }

    func testARebuildThatNeverAnswersTimesOut() throws {
        let rig = try Rig()
        rig.bind()
        openMenu(rig, section: "engine1")
        rig.editor.menuMove(1)
        rig.editor.menuPush()
        rig.editor.closeMenu()
        pressApply(rig)
        rig.pump()
        XCTAssertTrue(rig.editor.rebuildInFlight)
        rig.fire(upTo: 60)
        XCTAssertFalse(rig.editor.rebuildInFlight)
        XCTAssertTrue(rig.view.footerWarning)
    }

    func testAutomatedDeviceWarnsOnceBeforeApplying() throws {
        let rig = try Rig(automated: true)
        rig.bind()
        openMenu(rig, section: "engine1")
        rig.editor.menuMove(1)
        rig.editor.menuPush()
        rig.editor.closeMenu()
        rig.forget()
        pressApply(rig)
        XCTAssertEqual(rig.view.footer, "D8 again to apply · Live automation on Pigments is lost")
        XCTAssertTrue(rig.view.footerWarning)
        XCTAssertFalse(rig.editor.rebuildInFlight)
        XCTAssertTrue(rig.sent.isEmpty, "nothing is read or rebuilt until the second press")
        rig.editor.d8(shift: false)
        XCTAssertTrue(rig.editor.rebuildInFlight)
        XCTAssertEqual(rig.commands("pigments.read").count, 1)
    }

    func testMakeEditableRebuildsFromInitWithTheValuesOfParametersMappedByName() throws {
        let rig = try Rig(.noID)
        rig.bind()
        XCTAssertEqual(rig.view.buttonLabels[7], "Make editable")
        // A parameter Live has by name: Engine 1 Coarse.
        let coarse = try XCTUnwrap(rig.index(ofParamNamed: "Coarse", in: "engine1"))
        let plain = try XCTUnwrap(rig.editor.binding?.paramAtIndex[coarse])
        let key = try XCTUnwrap(plain.key)
        rig.live[coarse] = 0.640625
        rig.forget()
        rig.editor.d8(shift: false)
        XCTAssertTrue(rig.sent.isEmpty, "the first press only says what the rebuild starts from")
        XCTAssertEqual(rig.view.footer, "D8 again to rebuild · edits in Pigments’ window are lost · from Init (no matching preset)")
        rig.editor.d8(shift: false)
        rig.pump()
        XCTAssertEqual(rig.backend.scratchCalls.count, 1, "Init is the base when no preset matches the rack name")
        let result = try rig.written()
        XCTAssertEqual(try XCTUnwrap(result.double(key)), 0.640625, accuracy: 1e-6)
        let rebuild = try XCTUnwrap(rig.commands("pigments.rebuild").first)
        XCTAssertTrue(rebuild["replaceId"] is NSNull, "there is no MK3 id to replace")
        XCTAssertEqual(rebuild["rackName"] as? String, "Someone's Pigments")
    }

    func testMakeEditableWithoutAnInitTemplateSaysSo() throws {
        let rig = try Rig(.noID, initData: false)
        rig.bind()
        rig.editor.d8(shift: false)
        rig.pump()
        XCTAssertFalse(rig.editor.rebuildInFlight)
        XCTAssertTrue(rig.backend.scratchCalls.isEmpty)
        XCTAssertTrue(rig.view.footerWarning)
    }

    func testNestedAndVersionMismatchedPigmentsCannotStageStructure() throws {
        let nested = try Rig(nested: true)
        nested.bind()
        nested.editor.d8(shift: false)
        XCTAssertFalse(nested.editor.menuOpen)
        XCTAssertEqual(nested.view.footer, "Inside your own Rack · can't be rebuilt")

        let old = try Rig()
        old.backend.structuralEditsAllowed = false
        old.bind()
        old.editor.d8(shift: false)
        XCTAssertFalse(old.editor.menuOpen)
        XCTAssertTrue(old.view.footer.hasPrefix("Structure editing is off"), old.view.footer)
        old.editor.setModAssign(true)
        old.touch(index: 1)
        old.editor.modPad(printed: 0, erase: false, page: 0)
        XCTAssertTrue(old.editor.staged.isEmpty)
        // Parameters still work.
        XCTAssertEqual(old.editor.knobTouched(0, erase: false), .handled, "mod assign takes the touch")
        old.editor.setModAssign(false)
        XCTAssertEqual(old.editor.knobTouched(0, erase: false), .gesture)
    }

    // MARK: Reset, snapshots, randomize, save

    func testEraseTouchResetsAKnobToTheBaseline() throws {
        let rig = try Rig()
        rig.bind()
        rig.go(to: "engine1")
        let slot = try XCTUnwrap(rig.editor.slot(at: 0)?.liveIndex)
        let baseline = try XCTUnwrap(rig.live[slot])
        rig.live[slot] = 0.9
        rig.forget()
        XCTAssertEqual(rig.editor.knobTouched(0, erase: true), .handled)
        let set = try XCTUnwrap(rig.commands("pigments.set").first)
        let pair = try XCTUnwrap((set["values"] as? [[Any]])?.first)
        XCTAssertEqual(pair[0] as? Int, slot, "the index is an Int")
        XCTAssertEqual(try XCTUnwrap(pair[1] as? Double), baseline, accuracy: 1e-9)
        XCTAssertEqual(rig.editor.knobTouched(0, erase: false), .gesture, "a plain touch is a normal gesture")
    }

    func testSnapshotsStoreAndRecallInOneWrite() throws {
        let rig = try Rig()
        rig.bind()
        rig.editor.recallSnapshot()
        XCTAssertEqual(rig.view.footer, "No snapshot yet · SHIFT + MACRO stores one")

        rig.editor.storeSnapshot()
        rig.pump()
        for index in rig.live.keys { rig.live[index] = min(1, (rig.live[index] ?? 0) + 0.1) }
        rig.editor.storeSnapshot()
        rig.pump()
        XCTAssertEqual(rig.view.footer, "Stored snapshot B")

        rig.forget()
        rig.editor.recallSnapshot()
        var sets = rig.commands("pigments.set")
        XCTAssertEqual(sets.count, 1)
        XCTAssertTrue(sets.allSatisfy { ($0["values"] as? [[Any]])?.count ?? 99 <= 128 })
        var pairs = sets.flatMap { $0["values"] as? [[Any]] ?? [] }
        XCTAssertEqual(pairs.count, 128)
        XCTAssertTrue(pairs.allSatisfy { $0[0] is Int && $0[1] is Double })
        let first = try XCTUnwrap(pairs.first { $0[0] as? Int == 1 })
        let baseline = try XCTUnwrap(rig.archive.double(try XCTUnwrap(rig.window.params[0].key)) ?? 0.5)
        XCTAssertEqual(try XCTUnwrap(first[1] as? Double), baseline, accuracy: 1e-6, "A is the first snapshot")

        rig.forget()
        rig.editor.recallSnapshot()
        sets = rig.commands("pigments.set")
        pairs = sets.flatMap { $0["values"] as? [[Any]] ?? [] }
        let second = try XCTUnwrap(pairs.first { $0[0] as? Int == 1 })
        XCTAssertEqual(try XCTUnwrap(second[1] as? Double), min(1, baseline + 0.1), accuracy: 1e-6, "then B")
        XCTAssertNotNil(rig.view.blend, "with both stored, knob 8 blends")

        // Knob 8 blends A to B while the overlay is open.
        rig.forget()
        XCTAssertTrue(rig.editor.knobTurned(7, delta: 10, span: 127, fine: false))
        XCTAssertTrue(rig.editor.knobTurned(7, delta: 10, span: 127, fine: false))
        XCTAssertTrue(rig.commands("pigments.set").isEmpty, "ticks are gathered, not sent one by one")
        XCTAssertEqual(rig.editor.knobTouched(7, erase: false), .handled, "touching knob 8 to blend starts no gesture")
        rig.fire(upTo: blendInterval)
        let blendSets = rig.commands("pigments.set")
        XCTAssertFalse(blendSets.isEmpty)
        XCTAssertEqual(blendSets.count, 1, "one write of the blend for both ticks")
        XCTAssertTrue(rig.commands("pigments.set").allSatisfy { ($0["values"] as? [[Any]])?.count ?? 99 <= 128 })
        XCTAssertFalse(rig.commands("pigments.set").isEmpty)
        // The overlay closes by itself.
        rig.fire(upTo: 10)
        XCTAssertNil(rig.view.blend)
    }

    func testRandomizeNudgesOnlyContinuousParametersOfTheCurrentSection() throws {
        let rig = try Rig()
        rig.bind()
        rig.go(to: "filter1")
        let section = try XCTUnwrap(rig.editor.currentSection)
        let indices = Set(section.subpages.flatMap { $0.slots.compactMap { $0?.liveIndex } })
        rig.randomValue = 1.0
        rig.forget()
        rig.editor.randomizeSection()
        rig.pump()
        let sets = rig.commands("pigments.set")
        XCTAssertFalse(sets.isEmpty)
        XCTAssertTrue(sets.allSatisfy { ($0["values"] as? [[Any]])?.count ?? 99 <= 128 })
        let pairs = sets.flatMap { $0["values"] as? [[Any]] ?? [] }
        XCTAssertFalse(pairs.isEmpty)
        for pair in pairs {
            let index = try XCTUnwrap(pair[0] as? Int)
            let value = try XCTUnwrap(pair[1] as? Double)
            XCTAssertTrue(indices.contains(index), "only this section")
            XCTAssertTrue((0...1).contains(value))
            let name = rig.window.params[index - 1].name
            XCTAssertNil(name.range(of: "Type|Mode|On/Off|Bypass", options: [.regularExpression, .caseInsensitive]), "\(name) is discrete")
            XCTAssertEqual(value, min(1, (rig.live[index] ?? 0) + 0.2), accuracy: 1e-9)
        }
    }

    func testSaveWritesTheLiveValuesToTheUserLibraryUnderTheRacksName() throws {
        let rig = try Rig()
        rig.bind()
        let coarse = try XCTUnwrap(rig.index(ofParamNamed: "Coarse", in: "engine1"))
        rig.live[coarse] = 0.3125
        rig.forget()
        rig.editor.save()
        rig.pump()
        let saved = try XCTUnwrap(rig.backend.saved.first)
        XCTAssertEqual(saved.name, "Warm Pad")
        XCTAssertEqual(saved.macros, ["Brightness", "Timbre", "Time", "FX"])
        let archive = try PigmentsArchive(data: saved.archive)
        XCTAssertEqual(try XCTUnwrap(archive.double(try XCTUnwrap(rig.window.params[coarse - 1].key))), 0.3125, accuracy: 1e-6)
        XCTAssertTrue(rig.view.footer.hasPrefix("Saved Warm Pad"), rig.view.footer)

        // A generic rack name gets a dated one.
        let generic = try Rig()
        generic.device.rack = "MK3 Pigments"
        generic.bind()
        generic.editor.save()
        generic.pump()
        XCTAssertEqual(generic.backend.saved.first?.name, "Pigments 2026-12-08")

        // The Type tags come from the preset the rack is named after.
        let tagged = try Rig()
        tagged.backend.rackPresets["Warm Pad"] = PigmentsPreset(name: "Warm Pad", author: "", bank: "", types: ["Synth Pad", "Init"],
                                                                characters: [], comment: "", nksfPath: "/x", previewPath: nil, macroNames: [])
        tagged.bind()
        tagged.editor.save()
        tagged.pump()
        XCTAssertEqual(tagged.backend.saved.first?.types, ["Synth Pad"])

        // No state, nothing to save.
        let unknown = try Rig(.noID)
        unknown.bind()
        unknown.editor.save()
        XCTAssertTrue(unknown.backend.saved.isEmpty)
        XCTAssertTrue(unknown.view.footerWarning)
    }

    func testSaveAsksForANameAndWarnsAboutStagedEdits() throws {
        let rig = try Rig()
        rig.bind()
        var asked = [String]()
        var reply: ((String?) -> Void)?
        rig.editor.askName = { suggested, answer in
            asked.append(suggested)
            reply = answer
        }
        rig.forget()
        rig.editor.save()
        XCTAssertEqual(asked, ["Warm Pad"])
        XCTAssertTrue(rig.sent.isEmpty, "nothing is read before the name is given")
        reply?(nil)
        rig.pump()
        XCTAssertTrue(rig.backend.saved.isEmpty)
        XCTAssertEqual(rig.view.footer, "Save cancelled")

        rig.editor.save()
        reply?("  Glassy Keys ")
        rig.pump()
        XCTAssertEqual(rig.backend.saved.last?.name, "Glassy Keys")

        // With an edit staged the first press only warns; the second saves the sound Live plays, without it.
        rig.clock.addTimeInterval(5)
        openMenu(rig, section: "engine1")
        rig.editor.menuMove(1)
        rig.editor.menuPush()
        rig.editor.closeMenu()
        XCTAssertFalse(rig.editor.staged.isEmpty)
        asked.removeAll()
        rig.editor.save()
        XCTAssertTrue(asked.isEmpty)
        XCTAssertTrue(rig.view.footerWarning)
        XCTAssertTrue(rig.view.footer.contains("Apply first"), rig.view.footer)
        rig.editor.save()
        XCTAssertEqual(asked.count, 1)
        reply?("Without Changes")
        rig.pump()
        XCTAssertEqual(rig.backend.saved.last?.name, "Without Changes")
        XCTAssertFalse(rig.editor.staged.isEmpty, "saving keeps the staged edits")
    }

    func testSamplePickerStagesSlotOneAndApplyWritesTheSampleObject() throws {
        XCTAssertEqual(PigmentsEditor.sampleLabels(["Factory/Classic Samples/Vocal/Female Uuh.wav", "Factory/Drums/Kick.wav", "Factory/Loops/Kick.wav"]),
                       ["Female Uuh", "Kick · Drums", "Kick · Loops"])
        let rig = try Rig()
        rig.bind()
        openMenu(rig, section: "engine1")
        XCTAssertFalse(rig.view.menuRows.contains { $0.title == "Sample" })
        // Engine 1 to Sample: its sample can be chosen.
        rig.editor.menuPush()
        let types = rig.view.menuRows.map(\.title)
        rig.editor.menuMove(try XCTUnwrap(types.firstIndex(of: "Sample")) - (try XCTUnwrap(rig.view.menuRows.firstIndex { $0.selected })))
        rig.editor.menuPush()
        selectRow(rig, "Sample")
        rig.editor.menuPush()
        // A folder first, then its files.
        XCTAssertEqual(rig.view.menuRows.map(\.title), ["Classic Samples · 1", "Drums · 1", "Loops · 1"])
        rig.editor.menuMove(2)
        rig.editor.menuPush()
        XCTAssertEqual(rig.view.menuRows.map(\.title), ["Kick · Loops"])
        rig.editor.menuBack()
        XCTAssertEqual(rig.view.menuRows.first { $0.selected }?.title, "Loops · 1", "tilt left goes back to the folders")
        rig.editor.menuPush()
        rig.editor.menuPush()
        XCTAssertEqual(rig.editor.staged.samples[1], "Factory/Loops/Kick.wav")
        XCTAssertEqual(rig.view.menuRows.first { $0.title == "Sample" }?.detail, "Kick · Loops")
        XCTAssertEqual(rig.editor.staged.count, 2)
        rig.editor.closeMenu()

        rig.forget()
        pressApply(rig)
        rig.pump()
        let result = try rig.written()
        XCTAssertEqual(result.blob("Engine1_GranularAudioSampleObject1"), PigmentsSampleObject.blob(path: "Factory/Loops/Kick.wav"))
    }

    func testAnalogOscillatorWavesStageAndApply() throws {
        let rig = try Rig()
        rig.bind()
        openMenu(rig, section: "engine1")
        guard rig.view.menuRows.contains(where: { $0.title == "Osc 1 wave" }) else {
            throw XCTSkip("the test state's engine 1 isn't Analog")
        }
        let before = try XCTUnwrap(rig.view.menuRows.first { $0.title == "Osc 1 wave" }?.detail)
        let target = before == "Square" ? "Sine" : "Square"
        selectRow(rig, "Osc 1 wave")
        rig.editor.menuPush()
        let at = try XCTUnwrap(rig.view.menuRows.firstIndex { $0.title == target })
        rig.editor.menuMove(at - (try XCTUnwrap(rig.view.menuRows.firstIndex { $0.selected })))
        rig.editor.menuPush()
        XCTAssertEqual(rig.view.menuRows.first { $0.title == "Osc 1 wave" }?.detail, target)
        XCTAssertEqual(rig.editor.staged.count, 1)
        rig.editor.closeMenu()

        rig.forget()
        pressApply(rig)
        rig.pump()
        let result = try rig.written()
        XCTAssertEqual(PigmentsAnalogWave.name(in: result, engine: 1, osc: 1), target)
    }

    // MARK: Mod assign

    func testModAssignPadLightsFollowTheSourceGroupsAndPageTwoShowsTheRest() throws {
        let rig = try Rig()
        rig.bind()
        rig.editor.setModAssign(true)
        XCTAssertTrue(rig.editor.modAssignActive)
        var colors = Set<UInt8>()
        for printed in 0..<16 {
            let (color, level) = rig.editor.padLight(printed: printed, page: 0)
            XCTAssertNotEqual(color, .off, "pad \(printed + 1) has a source on page 1")
            _ = level
            colors.insert(UInt8(color.rawValue))
        }
        XCTAssertGreaterThan(colors.count, 3, "groups have their own colours")
        for token in ["Macro 1", "Env VCA", "LFO 1", "Func 1", "Comb 1"] {
            let source = try XCTUnwrap(rig.catalog.modSources.first { $0.token == token })
            let printed = try XCTUnwrap(PigmentsEditor.sourcePages[0].firstIndex(of: token) ?? PigmentsEditor.sourcePages[1].firstIndex(of: token))
            let page = PigmentsEditor.sourcePages[0].contains(token) ? 0 : 1
            XCTAssertEqual(rig.editor.padLight(printed: printed, page: page).0, PigmentsEditor.lightColor(source.color), token)
        }
        XCTAssertEqual(rig.editor.padLight(printed: 0, page: 1).0 == .off, false)
        XCTAssertEqual(rig.editor.padLight(printed: 15, page: 1).0, .off, "page 2 has 8 sources")
        // A routed pad is brighter than an unrouted one.
        let route = try XCTUnwrap(rig.structure.routes.first { $0.destination == "Engine1 Volume" })
        let volume = try XCTUnwrap(rig.window.params.firstIndex { param in
            rig.catalog.modDestinations.first { $0.token == route.destination }?.paramId == param.id
        }.map { $0 + 1 })
        rig.touch(index: volume)
        let routed = try XCTUnwrap(PigmentsEditor.sourcePages[0].firstIndex(of: route.source))
        let spare = try XCTUnwrap(PigmentsEditor.sourcePages[0].firstIndex { token in token != route.source && !rig.structure.routes.contains { r in r.source == token && r.destination == route.destination } })
        XCTAssertNotEqual(rig.editor.padLight(printed: routed, page: 0).1, rig.editor.padLight(printed: spare, page: 0).1)
        rig.editor.setModAssign(false)
        XCTAssertFalse(rig.editor.modAssignActive)
    }

    func testModPadsDoNothingWithoutATargetKnob() throws {
        let rig = try Rig()
        rig.bind()
        rig.editor.setModAssign(true)
        XCTAssertTrue(rig.editor.modPad(printed: 0, erase: false, page: 0), "the pad is still consumed")
        XCTAssertTrue(rig.editor.staged.isEmpty)
        XCTAssertEqual(rig.view.footer, "Touch a knob first, then tap a source")
        rig.editor.setModAssign(false)
        XCTAssertFalse(rig.editor.modPad(printed: 0, erase: false, page: 0), "outside mod assign pads aren't the editor's")
    }

    func testVariationVariesWholeEnginesButLeavesPitchAndSwitchesAlone() throws {
        let rig = try Rig()
        func keeps(_ key: String) throws -> Bool {
            PigmentsEditor.variationKeeps(try XCTUnwrap(rig.catalog.params.first { $0.key == key }, key))
        }
        for key in ["Engine1_WTOsc_FrameIndex", "Engine1_WTOsc_FMAmount", "Engine1_SampleGranularOsc_Start",
                    "Engine1_SampleGranularOsc_Speed", "LFO1_Waveform", "Engine1_WTOsc_UnisonDetune"] {
            XCTAssertFalse(try keeps(key), key)
        }
        for key in ["Engine1_Coarse", "Engine1_Fine", "Engine1_VA3Osc_Osc1Range", "Engine1_VA3Osc_UnisonOn", "LFO1_Unipolar",
                    "Env1_ReleaseLink", "Engine1_WTOsc_MainVolume", "Engine1_Bypass", "Engine1_SampleGranularOsc_SamplePick"] {
            XCTAssertTrue(try keeps(key), key)
        }
    }

    func testRowsWithLiveRenamedParametersStillMatch() {
        let attack = CatalogParam(id: 1, name: "Env VCA Attack", key: "Env1_Attack")
        XCTAssertTrue(PigmentsEditor.rowMatches("Env Amp Attack", attack))
        XCTAssertFalse(PigmentsEditor.rowMatches("Cutoff", attack))
        XCTAssertTrue(PigmentsEditor.rowMatches("Aux Send Volume", CatalogParam(id: 2, name: "Voice Send Level")))
    }

    func testAnalogWavesFollowThePresetVersionsList() {
        XCTAssertEqual(PigmentsAnalogWave.value(for: "Saw", version: [7, 0, 1]), 0.5)
        XCTAssertEqual(PigmentsAnalogWave.value(for: "Saw", version: [1, 0, 0]) ?? -1, 2.0 / 3, accuracy: 1e-6)
        XCTAssertNil(PigmentsAnalogWave.value(for: "Ramp", version: [1, 0, 0]), "Ramp arrived in 2.80.2")
        XCTAssertEqual(PigmentsAnalogWave.value(for: "Tri", version: [0, 5, 0]) ?? -1, 1, accuracy: 1e-6, "the first list ends with Tri")
    }

    func testHarmonicTwoShepardGainIsEngineTwos() throws {
        let rig = try Rig()
        let dest = try XCTUnwrap(rig.catalog.modDestinations.first { $0.token == "HO2 ShepGain" })
        let param = try XCTUnwrap(rig.catalog.params.first { $0.id == dest.paramId })
        XCTAssertEqual(param.key, "Engine2_HarmonicOsc_ShepGain")
    }

    // MARK: Faces

    private func face(_ view: SoundEditorView, _ panel: Int) -> [UInt8] {
        MK3DisplayProtocol.rgb565(from: PanelFace.pigmentsEditor(view, panel: panel).render())
    }

    func testBothPanelsRenderTheEditorAndChangeWithItsState() throws {
        let rig = try Rig()
        rig.bind()
        rig.go(to: "engine1")
        let page = try decodePage(#"{"mode":"Device","generation":1,"rows":["#
            + (0..<8).map { #"{"label":"\#(rig.editor.slot(at: $0)?.param.name ?? "")","value":"\#($0 * 10)%","norm":\#(Double($0) / 8)}"# }
                .joined(separator: ",") + "]}")
        let rows = try XCTUnwrap(page.rows)
        let plain = rig.editor.view(rows: rows)
        XCTAssertEqual(plain.tiles.count, 8)
        XCTAssertEqual(plain.tiles[0].label, rig.editor.slot(at: 0)?.param.name)
        XCTAssertEqual(plain.tiles[1].value, "10%")

        let left = face(plain, 0), right = face(plain, 1)
        XCTAssertEqual(left.count, MK3DisplayProtocol.width * MK3DisplayProtocol.height * 2)
        XCTAssertEqual(right.count, left.count)
        XCTAssertGreaterThan(Set(left).count, 8, "the left display isn't blank")
        XCTAssertGreaterThan(Set(right).count, 8, "the right display isn't blank")
        XCTAssertNotEqual(left, right)

        // The structure menu, mod assign and a staged change each change the picture.
        rig.editor.d8(shift: false)
        let menu = rig.editor.view(rows: rows)
        XCTAssertNotNil(menu.menuTitle)
        XCTAssertNotEqual(face(menu, 0), left)
        rig.editor.closeMenu()
        rig.editor.setModAssign(true)
        rig.touch(index: try XCTUnwrap(rig.editor.slot(at: 0)?.liveIndex))
        let mod = rig.editor.view(rows: rows, shift: false)
        XCTAssertEqual(mod.chips.count, 16)
        XCTAssertNotEqual(face(mod, 0), left)
        XCTAssertNotEqual(face(mod, 0), face(rig.editor.view(rows: rows, shift: true), 0), "SHIFT shows the second page")
        XCTAssertNotEqual(face(mod, 1), right, "the target knob is marked")

        // Hidden and empty tiles, and the footer's warning colour, render too.
        rig.editor.setModAssign(false)
        rig.go(to: "engine2")
        XCTAssertTrue(rig.view.tiles.contains { $0.state == .hidden })
        XCTAssertNotEqual(face(rig.editor.view(rows: rows), 1), right)
        let warned = SoundEditorView(tiles: plain.tiles, footer: "Not in window · D8 adds it", footerWarning: true)
        XCTAssertNotEqual(face(warned, 1), face(SoundEditorView(tiles: plain.tiles), 1))
        // An editor with no window yet still draws.
        XCTAssertGreaterThan(Set(face(SoundEditorView(), 0)).count, 0)
    }

    func testRendersAreIncrementalSafe() throws {
        let rig = try Rig()
        rig.bind()
        let before = PanelFace.pigmentsEditor(rig.view, panel: 1)
        rig.editor.stepSection(2)
        let after = PanelFace.pigmentsEditor(rig.view, panel: 1)
        let canvas = before.render()
        _ = after.render(into: canvas, replacing: before)
        XCTAssertTrue(MK3DisplayProtocol.rgb565(from: canvas) == MK3DisplayProtocol.rgb565(from: after.render()))
    }

    // MARK: Hardware controls through PageControls

    private func hostRig() throws -> (host: MK3LiveHost.Host, rig: Rig) {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "s"
        let rig = try Rig(editor: host.pigmentsEditor)
        let page = try decodePage(#"{"mode":"Device","generation":1,"banks":["Bank"],"rows":[]}"#)
        host.controls.receive(page)
        rig.bind()
        return (host, rig)
    }

    private func press(_ host: MK3LiveHost.Host, _ button: MK3Button) {
        XCTAssertTrue(host.controls.button(button, down: true), "\(button) down")
        XCTAssertTrue(host.controls.button(button, down: false), "\(button) up")
    }

    func testArrowsD1ToD8AndShiftDriveTheEditorFromTheHardware() throws {
        let (host, rig) = try hostRig()
        XCTAssertTrue(host.controls.editorOn)
        XCTAssertEqual(host.guidePage, "Pigments")
        let ids = rig.editor.sections.map(\.id)
        press(host, .d3)
        XCTAssertEqual(rig.editor.subpageIndex, 2)
        press(host, .d1)
        XCTAssertEqual(rig.editor.subpageIndex, 0)
        press(host, .arrowRight)
        XCTAssertEqual(rig.editor.sectionID, ids[1])
        press(host, .arrowLeft)
        XCTAssertEqual(rig.editor.sectionID, ids[0])

        host.shiftHeld = true
        press(host, .arrowRight)
        host.shiftHeld = false
        XCTAssertEqual(rig.editor.currentSection?.group, "Modulators", "SHIFT + ▶ is the next group")

        // D8: Structure menu on the Synth group, the 4-D drives it and any other button closes it.
        rig.editor.stepGroup(-1)
        press(host, .d8)
        XCTAssertTrue(rig.editor.menuOpen)
        let before = rig.view.menuRows.firstIndex { $0.selected }
        XCTAssertTrue(host.controls.button(.navDown, down: true))
        XCTAssertEqual(rig.view.menuRows.firstIndex { $0.selected }, (before ?? 0) + 1)
        XCTAssertTrue(host.controls.button(.navPush, down: true))
        XCTAssertFalse(rig.editor.staged.isEmpty, "push stages the highlighted item")
        press(host, .d2)
        XCTAssertFalse(rig.editor.menuOpen, "another button closes the menu")
        XCTAssertEqual(rig.editor.subpageIndex, 1, "and still does its job")

        // SHIFT + D8 discards.
        host.shiftHeld = true
        press(host, .d8)
        host.shiftHeld = false
        XCTAssertTrue(rig.editor.staged.isEmpty)
        // D1-D8 lights: the sub-page is lit hard, the rest soft.
        let frame = host.ledFrame()
        XCTAssertEqual(frame.buttons[MK3Button.d2.whiteLEDAddr! - 1], 63)
        XCTAssertEqual(frame.buttons[MK3Button.d1.whiteLEDAddr! - 1], 28)
        XCTAssertEqual(frame.buttons[MK3Button.d8.whiteLEDAddr! - 1], 28)
    }

    func testSamplingTurnsPadsIntoModSourcesAndShiftPickstheSecondPage() throws {
        let (host, rig) = try hostRig()
        let coarse = try XCTUnwrap(rig.index(ofParamNamed: "Coarse", in: "engine1"))
        let spot = try XCTUnwrap(rig.locate(index: coarse))
        rig.go(to: spot.section)
        rig.editor.selectSubpage(spot.subpage)
        let knobTouch: [MK3Button] = [.knobTouch1, .knobTouch2, .knobTouch3, .knobTouch4, .knobTouch5, .knobTouch6, .knobTouch7, .knobTouch8]
        XCTAssertTrue(host.controls.button(knobTouch[spot.knob], down: true))
        XCTAssertTrue(host.controls.button(knobTouch[spot.knob], down: false))
        let token = try XCTUnwrap(rig.destinationToken(for: coarse))

        // Without SAMPLING a pad is not the editor's.
        XCTAssertFalse(host.controls.pad(12, pressure: 1500))
        XCTAssertTrue(rig.editor.staged.isEmpty)
        _ = host.controls.pad(12, pressure: 0)

        XCTAssertTrue(host.controls.button(.sampling, down: true))
        XCTAssertTrue(rig.editor.modAssignActive)
        // Printed pad 1 is HID pad 12.
        XCTAssertTrue(host.controls.pad(12, pressure: 1500), "the pad is intercepted")
        XCTAssertFalse(host.bank.isSounding(12))
        XCTAssertEqual(rig.editor.staged.routeAdds.keys.map(\.source), ["Macro 1"])
        XCTAssertEqual(rig.editor.staged.routeAdds.keys.first?.destination, token)
        XCTAssertTrue(host.controls.pad(12, pressure: 1600), "holding doesn't add it twice")
        XCTAssertEqual(rig.editor.staged.routeAdds.count, 1)
        XCTAssertTrue(host.controls.pad(12, pressure: 0), "the release is intercepted too")
        XCTAssertTrue(host.controls.controlPads.isEmpty)

        // The amount is the knob while SAMPLING is held.
        XCTAssertTrue(host.controls.turn(spot.knob, delta: 10, span: 127))
        let id = try XCTUnwrap(rig.editor.staged.routeAdds.keys.first)
        XCTAssertEqual(try XCTUnwrap(rig.editor.staged.routeAdds[id]), 0.8, accuracy: 1e-6)

        // The pad LEDs show the sources, not the Drum Rack.
        let frame = host.ledFrame()
        let (color, level) = rig.editor.padLight(printed: 0, page: 0)
        XCTAssertEqual(frame.padsStrip[25 + 12], MK3LEDFrame.indexed(color, level))
        let (other, otherLevel) = rig.editor.padLight(printed: 7, page: 0)
        XCTAssertEqual(frame.padsStrip[25 + PadBank.printedIndex(7)], MK3LEDFrame.indexed(other, otherLevel))

        // SHIFT shows page 2 and its pads are not Shift-pad shortcuts.
        host.shiftHeld = true
        XCTAssertTrue(host.controls.pad(12, pressure: 1500))
        XCTAssertEqual(rig.editor.staged.routeAdds.count, 2, "AT is the first source on page 2")
        XCTAssertTrue(rig.editor.staged.routeAdds.keys.contains { $0.source == "AT" })
        XCTAssertTrue(host.controls.pad(12, pressure: 0))
        host.shiftHeld = false

        // ERASE + pad removes the route again.
        XCTAssertFalse(host.controls.button(.erase, down: true), "ERASE only records that it is held")
        XCTAssertTrue(host.controls.pad(12, pressure: 1500))
        XCTAssertEqual(rig.editor.staged.routeAdds.count, 1)
        XCTAssertTrue(host.controls.pad(12, pressure: 0))
        XCTAssertFalse(host.controls.button(.erase, down: false))

        // Letting go of SAMPLING gives the pads back.
        XCTAssertTrue(host.controls.button(.sampling, down: false))
        XCTAssertFalse(rig.editor.modAssignActive)
        XCTAssertFalse(host.controls.pad(12, pressure: 1500))
        _ = host.controls.pad(12, pressure: 0)
        XCTAssertEqual(rig.editor.staged.routeAdds.count, 1)
    }

    func testEraseTouchAndFileSaveAndMacroVariationOnAnMK3State() throws {
        let (host, rig) = try hostRig()
        rig.go(to: "engine1")
        let knobTouch: [MK3Button] = [.knobTouch1, .knobTouch2, .knobTouch3, .knobTouch4, .knobTouch5, .knobTouch6, .knobTouch7, .knobTouch8]
        rig.forget()
        XCTAssertFalse(host.controls.button(.erase, down: true), "ERASE only records that it is held")
        XCTAssertTrue(host.controls.button(knobTouch[0], down: true))
        XCTAssertEqual(rig.commands("pigments.set").count, 1, "ERASE + touch resets to the baseline")
        XCTAssertTrue(host.controls.button(knobTouch[0], down: false))
        XCTAssertFalse(host.controls.button(.erase, down: false))

        // SHIFT + FILE saves, FILE alone does not.
        rig.forget()
        XCTAssertFalse(host.controls.button(.fileSave, down: true))
        XCTAssertTrue(rig.sent.isEmpty)
        host.shiftHeld = true
        XCTAssertTrue(host.controls.button(.fileSave, down: true))
        host.shiftHeld = false
        rig.pump()
        XCTAssertEqual(rig.backend.saved.count, 1)

        // SHIFT + MACRO stores a snapshot, MACRO recalls it, VARIATION randomizes the section.
        rig.forget()
        host.shiftHeld = true
        press(host, .macroSet)
        host.shiftHeld = false
        rig.pump()
        rig.forget()
        press(host, .macroSet)
        XCTAssertFalse(rig.commands("pigments.set").isEmpty)
        rig.forget()
        press(host, .variation)
        rig.pump()
        XCTAssertFalse(rig.commands("pigments.set").isEmpty)
    }

    func testMacroAndVariationKeepTheirRackBehaviourOnAPigmentsTheMK3DidNotBuild() throws {
        let (host, rig) = try hostRigWithoutID()
        rig.forget()
        host.controls.button(.macroSet, down: true)
        host.controls.button(.macroSet, down: false)
        host.controls.button(.variation, down: true)
        host.controls.button(.variation, down: false)
        rig.pump()
        XCTAssertTrue(rig.commands("pigments.set").isEmpty, "no snapshots without a state")
        XCTAssertTrue(rig.commands("pigments.read").isEmpty)
    }

    private func hostRigWithoutID() throws -> (host: MK3LiveHost.Host, rig: Rig) {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "s"
        let rig = try Rig(.noID, editor: host.pigmentsEditor)
        host.controls.receive(try decodePage(#"{"mode":"Device","generation":1,"banks":["Bank"],"rows":[]}"#))
        rig.bind()
        return (host, rig)
    }

    func testOtherPagesAreLeftAlone() throws {
        _ = NSApplication.shared
        let host = MK3LiveHost.Host()
        host.session = "s"
        let rig = try Rig(editor: host.pigmentsEditor)
        host.controls.receive(try decodePage(#"{"mode":"Mixer","generation":1,"rows":[]}"#))
        rig.bind()
        XCTAssertFalse(host.controls.editorOn)
        XCTAssertEqual(host.guidePage, "Mixer")
        host.controls.button(.d3, down: true)
        host.controls.button(.d3, down: false)
        XCTAssertEqual(rig.editor.subpageIndex, 0)
    }

    // MARK: Button guide

    func testPigmentsLegendCoversEveryEditorControlInTwentyTwoLines() {
        let legend = ButtonGuide.legend(page: "Pigments")
        XCTAssertGreaterThan(legend.count, 15)
        XCTAssertLessThanOrEqual(legend.count, 22)
        XCTAssertFalse(legend.contains { $0.action.isEmpty || $0.action == "—" })
        let buttons = legend.map(\.button)
        for name in ["Knobs", "◀ ▶", "Encoder", "Encoder push", "D1 – D7", "D8", "SAMPLING", "FILE", "MACRO", "VARIATION", "ERASE", "Pads"] {
            XCTAssertTrue(buttons.contains(name), "\(name) is missing from \(buttons)")
        }
        XCTAssertEqual(legend.first { $0.button == "◀ ▶" }?.action.hasPrefix("⇧ Previous or next group"), true)
        XCTAssertEqual(legend.first { $0.button == "D8" }?.action.hasPrefix("⇧ Discard"), true)
        XCTAssertEqual(legend.first { $0.button == "MACRO" }?.action.hasPrefix("⇧ Store snapshot"), true)
        XCTAssertEqual(ButtonGuide.tooltip(for: .button(.d8), page: "Pigments")?.contains("SHIFT: Discard"), true)
        XCTAssertNotNil(ButtonGuide.tooltip(for: .button(.sampling), page: "Pigments"))
        XCTAssertNotNil(ButtonGuide.tooltip(for: .button(.sampling), page: "Drum"))
        XCTAssertNil(ButtonGuide.tooltip(for: .button(.d8), page: "Mixer"))
        XCTAssertEqual(ButtonGuide.tooltip(for: .button(.navPush), page: "Pigments")?.contains("SHIFT"), false, "SHIFT does nothing on the push")
    }

    // MARK: Wire

    func testLiveStateDecodesPigmentsFields() throws {
        let json = """
        {"pigments":{"id":"0123456789ab","chain":"MK3 Pigments 0123456789ab","rack":"Warm Pad","track":"Lead","locked":false,
        "nested":false,"count":129,"names":["Brightness","Timbre"],"automated":true,"scope":"device"},
        "pigmentsRead":{"token":4,"start":33,"values":[0.5,0.25]},
        "pigmentsRebuild":{"token":2,"status":"failed","message":"No device"}}
        """
        let state = try JSONDecoder().decode(LiveState.self, from: Data(json.utf8))
        XCTAssertEqual(state.pigments?.id, "0123456789ab")
        XCTAssertEqual(state.pigments?.count, 129)
        XCTAssertEqual(state.pigments?.automated, true)
        XCTAssertEqual(state.pigmentsRead, PigmentsReadResult(token: 4, start: 33, values: [0.5, 0.25]))
        XCTAssertEqual(state.pigmentsRebuild?.status, "failed")
    }
}
