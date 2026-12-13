import MK3Kit
import NativeSynthKit
import PanelKit
import XCTest
@testable import ControlLink
@testable import MK3LiveHost

/// A native synth editor with a fake Live: commands are recorded, reads answered from `values`, time and the scheduler
/// are manual, patches go to a temporary folder.
final class NativeRig {
    let editor: NativeSynthEditor
    let temp: URL
    var sent = [(action: String, fields: [String: Any])]()
    var scheduled = [(at: Double, work: () -> Void)]()
    var clock = 0.0
    var names: [String]
    var values: [Int: (norm: Double, raw: Double, quantized: Bool)] = [:]
    var device: NativeSynthDevice
    var watched = [SynthValues.Watched]()
    var options = [String: [String]]()
    var matrix: SynthMatrix?

    static let layouts: NativeLayoutFile = {
        let root = repositoryRoot
        return try! NativeLayoutFile.load(root.appendingPathComponent("mac/NativeSynthKit/Resources/layouts.json"))
    }()

    static func liveNames(_ cls: String) -> [String] {
        let root = repositoryRoot
        let data = try! Data(contentsOf: root.appendingPathComponent("Tests/NativeSynthKitTests/live-params.json"))
        let json = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
        let devices = json["devices"] as! [String: [String: Any]]
        return ["Device On"] + (devices[cls]!["names"] as! [String])
    }

    init(cls: String = "InstrumentVector", id: Int = 1, track: String = "Keys") {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("native-\(UUID().uuidString)")
        editor = NativeSynthEditor(layouts: Self.layouts)
        names = Self.liveNames(cls)
        device = NativeSynthDevice(id: id, cls: cls, kind: Self.layouts.devices[cls]?.title ?? cls, name: Self.layouts.devices[cls]?.title ?? cls,
                                   track: track, position: 0, count: names.count, layout: "L-\(cls)", names: names)
        for i in names.indices { values[i] = (0.5, Double(i), false) }
        editor.store = NativePatchStore(root: temp)
        editor.send = { [weak self] action, fields in self?.handle(action, fields) }
        editor.schedule = { [weak self] delay, work in
            guard let self else { return }
            self.scheduled.append((self.clock + delay, work))
        }
        editor.now = { [weak self] in Date(timeIntervalSinceReferenceDate: self?.clock ?? 0) }
        editor.random = { 1 }
        push()
    }

    deinit { try? FileManager.default.removeItem(at: temp) }

    func index(_ name: String) -> Int { names.firstIndex(of: name)! }

    func push(read: SynthReadResult? = nil, load: SynthLoadStatus? = nil) {
        editor.receive(device: device, values: SynthValues(id: device.id, values: watched),
                       options: SynthOptions(id: device.id, options: options), matrix: matrix, read: read, load: load)
    }

    func watch(_ name: String, norm: Double, text: String) {
        let i = index(name)
        watched.removeAll { $0.index == i }
        watched.append(.init(index: i, norm: norm, text: text))
    }

    /// Reads are answered on the spot, as Live would on its next tick.
    private func handle(_ action: String, _ fields: [String: Any]) {
        sent.append((action, fields))
        guard action == "synth.read", let token = fields["token"] as? Int, let start = fields["start"] as? Int,
              let count = fields["count"] as? Int else { return }
        let range = start..<min(names.count, start + count)
        let result = SynthReadResult(token: token, start: start, id: device.id, values: range.map { values[$0]!.norm },
                                     raw: range.map { values[$0]!.raw }, quantized: range.map { values[$0]!.quantized ? 1 : 0 },
                                     total: names.count)
        pendingReads.append(result)
    }

    var pendingReads = [SynthReadResult]()

    /// Deliver queued reads one state at a time until none are left.
    func settleReads() {
        while !pendingReads.isEmpty {
            let read = pendingReads.removeFirst()
            push(read: read)
        }
    }

    func advance(_ seconds: Double) {
        clock += seconds
        while let next = scheduled.enumerated().filter({ $0.element.at <= clock }).min(by: { $0.element.at < $1.element.at }) {
            scheduled.remove(at: next.offset)
            next.element.work()
        }
    }

    func last(_ action: String) -> [String: Any]? { sent.last { $0.action == action }?.fields }
    func all(_ action: String) -> [[String: Any]] { sent.filter { $0.action == action }.map(\.fields) }

    func pairs(_ fields: [String: Any]?) -> [[Double]] {
        ((fields?["values"] as? [[Any]]) ?? []).map { $0.map { ($0 as? Double) ?? Double(($0 as? Int) ?? -1) } }
    }
}

final class NativeSynthEditorTests: XCTestCase {
    func testDroppedChunkUnblocksQueuedReadAndIgnoresLateReply() throws {
        let rig = NativeRig(cls: "Operator")
        rig.settleReads()
        // Extend the fixture past the chunk boundary.
        rig.names.append("Extra")
        rig.values[rig.names.count - 1] = (0.5, 1, false)
        rig.device.count = rig.names.count
        rig.push()
        var completed = [Bool]()
        rig.editor.readAll { completed.append($0 != nil) }
        rig.editor.readAll { completed.append($0?.norms.count == rig.names.count - 1) }
        XCTAssertEqual(rig.pendingReads.count, 1)
        rig.advance(3)
        rig.push(read: rig.pendingReads.removeFirst())
        let late = try XCTUnwrap(rig.pendingReads.first)
        rig.pendingReads.removeAll()
        rig.advance(2)
        XCTAssertTrue(completed.isEmpty, "The second chunk gets its own deadline")
        rig.advance(2.1)
        XCTAssertEqual(completed, [false])
        rig.push(read: late)
        XCTAssertEqual(completed, [false])
        rig.settleReads()
        rig.advance(5)
        XCTAssertEqual(completed, [false, true])
    }

    func testDeviceSwitchCancelsOutstandingAndQueuedReads() {
        let rig = NativeRig()
        rig.settleReads()
        rig.editor.readAll { _ in XCTFail("Read from previous device") }
        rig.editor.readAll { _ in XCTFail("Queued read from previous device") }
        rig.device.id += 1
        rig.push()
        rig.settleReads()
        rig.advance(5)
    }

    func testReturningToDeviceRestoresSnapshotsButChangingDeviceDiscardsThem() {
        let rig = NativeRig()
        rig.settleReads()
        rig.editor.storeSnapshot()
        rig.editor.storeSnapshot()
        rig.settleReads()
        rig.editor.receive(device: nil)
        rig.push()
        rig.editor.recallSnapshot()
        XCTAssertNotNil(rig.editor.view(rows: []).blend)
        rig.device.id += 1
        rig.push()
        rig.sent.removeAll()
        rig.editor.recallSnapshot()
        XCTAssertNil(rig.editor.view(rows: []).blend)
        XCTAssertTrue(rig.all("synth.set").isEmpty)
    }

    func testLauncherPatchNamedInitIsSelectable() throws {
        let rig = NativeRig()
        let cls = rig.device.cls
        try rig.editor.store.save(NativePatch(cls: cls, name: "Init", values: [:]))
        let launcher = SynthLauncher(order: [cls], kinds: [:], store: rig.editor.store)
        XCTAssertNil(launcher.choose())
        launcher.move(1)
        guard case .patch("Init")? = launcher.choose()?.action else { return XCTFail("Expected a saved patch") }
    }

    func testBindsTheMainBankOnceNamesArriveAndThenOmitsThem() throws {
        let rig = NativeRig()
        XCTAssertTrue(rig.editor.isActive)
        let bind = try XCTUnwrap(rig.last("synth.bind"))
        XCTAssertEqual(bind["title"] as? String, "Main")
        XCTAssertEqual(bind["knownLayout"] as? String, "L-InstrumentVector")
        let indices = (bind["indices"] as? [Any])?.map { $0 as? Int }
        XCTAssertEqual(indices?.first ?? nil, rig.index("Osc 1 Pos"))
        // Live now omits the names: the editor keeps the layout it learnt.
        rig.device.names = []
        rig.push()
        XCTAssertTrue(rig.editor.isActive)
        XCTAssertEqual(rig.all("synth.bind").count, 1)
    }

    func testNavigationRebindsAndIsRememberedPerPlace() throws {
        let rig = NativeRig()
        rig.editor.stepSection(1)
        XCTAssertEqual(rig.editor.currentSection?.id, "osc1")
        XCTAssertEqual(rig.last("synth.bind")?["title"] as? String, "Osc 1 1")
        rig.editor.selectSubpage(1)
        XCTAssertEqual(rig.last("synth.bind")?["title"] as? String, "Osc 1 2")
        XCTAssertEqual(rig.editor.buttonLabels(), ["Wave", "Pitch", "", "", "", "", "", "Structure"])
        rig.editor.stepGroup(1)
        XCTAssertEqual(rig.editor.currentSection?.group, "Filters")

        // Another Wavetable elsewhere starts on Main; coming back finds the filter again.
        let here = rig.device
        rig.device = NativeSynthDevice(id: 2, cls: here.cls, track: "Pad", position: 0, count: here.count, layout: here.layout)
        rig.push()
        XCTAssertEqual(rig.editor.currentSection?.id, "main")
        rig.device = here
        rig.push()
        XCTAssertEqual(rig.editor.currentSection?.group, "Filters")
    }

    func testWatchedIndicesCoverDrawingsAndMenus() throws {
        let rig = NativeRig()
        rig.editor.stepGroup(2)    // Filters
        let watch = try XCTUnwrap(rig.last("synth.bind")?["watch"] as? [Int])
        for name in ["Flt 1 Freq", "Flt 1 Res", "Flt 1 Type", "Flt 1 Slope"] {
            XCTAssertTrue(watch.contains(rig.index(name)), name)
        }
        XCTAssertLessThanOrEqual(watch.count, NativeSynthEditor.maxWatch)
    }

    func testStructureMenuAuditionsWavetablesAndPutsTheOriginalBack() throws {
        let rig = NativeRig()
        rig.editor.stepSection(1)    // Osc 1
        let table = rig.index("Osc 1 Table")
        rig.options["p\(table)"] = ["Basic", "Glass", "Voices", "Noise"]
        rig.watch("Osc 1 Table", norm: 1.0 / 3, text: "Glass")
        rig.push()
        rig.editor.d8(shift: false)
        XCTAssertTrue(rig.editor.menuOpen)
        rig.editor.menuMove(1)    // Wavetable row
        rig.editor.menuPush()
        var view = rig.editor.view(rows: [])
        XCTAssertEqual(view.menuRows.map(\.title), ["Basic", "Glass", "Voices", "Noise"])
        XCTAssertEqual(view.menuRows.firstIndex { $0.selected }, 1)
        rig.sent.removeAll()
        rig.editor.menuMove(1)
        rig.editor.menuMove(1)
        XCTAssertTrue(rig.all("synth.set").isEmpty, "turning waits for the knob to rest")
        rig.advance(0.2)
        XCTAssertEqual(rig.pairs(rig.last("synth.set")), [[Double(table), 1.0]])
        rig.editor.menuBack()
        XCTAssertEqual(rig.pairs(rig.last("synth.set")), [[Double(table), 1.0 / 3]])
        view = rig.editor.view(rows: [])
        XCTAssertEqual(view.menuTitle, "Osc 1 · Structure")
        rig.editor.menuPush()
        rig.editor.menuMove(1)
        rig.editor.menuBack()
        rig.sent.removeAll()
        rig.advance(0.2)
        XCTAssertTrue(rig.all("synth.set").isEmpty, "A pending audition must not overwrite the restored choice")
    }

    func testLeavingBeforeReturnAuditionRestoresLastSentChoice() {
        for close in [true, false] {
            let rig = NativeRig()
            rig.editor.stepSection(1)
            let table = rig.index("Osc 1 Table")
            rig.options["p\(table)"] = ["Basic", "Glass"]
            rig.watch("Osc 1 Table", norm: 0, text: "Basic")
            rig.push()
            rig.editor.d8(shift: false)
            rig.editor.menuMove(1)
            rig.editor.menuPush()
            rig.editor.menuMove(1)
            rig.advance(0.2)
            XCTAssertEqual(rig.pairs(rig.last("synth.set")), [[Double(table), 1]])
            rig.editor.menuMove(-1)
            if close { rig.editor.closeMenu() } else { rig.editor.menuBack() }
            XCTAssertEqual(rig.pairs(rig.last("synth.set")), [[Double(table), 0]])
            rig.advance(0.2)
            XCTAssertEqual(rig.all("synth.set").count, 2)
        }
    }

    func testLauncherUsesInjectedCatalog() {
        var layouts = NativeRig.layouts
        layouts.order = ["Drift"]
        layouts.devices["Drift"]?.title = "Custom Drift"
        let editor = NativeSynthEditor(layouts: layouts)
        editor.openLauncher()
        XCTAssertEqual(editor.view(rows: []).menuRows.map(\.title), ["Custom Drift"])
    }

    func testPropertiesComeFromTheMenuToo() throws {
        let rig = NativeRig()
        rig.options["filter_routing"] = ["Serial", "Parallel", "Split"]
        rig.device.props = ["filter_routing": 0]
        rig.push()
        rig.editor.stepGroup(2)
        rig.editor.d8(shift: false)
        rig.editor.menuMove(4)
        rig.editor.menuPush()
        rig.editor.menuMove(2)
        rig.editor.menuPush()
        let prop = try XCTUnwrap(rig.last("synth.prop"))
        XCTAssertEqual(prop["name"] as? String, "filter_routing")
        XCTAssertEqual(prop["value"] as? Int, 2)
        XCTAssertEqual(prop["deviceId"] as? Int, 1)
    }

    func testWavetableModAssignAddsAndNudgesMatrixRoutes() throws {
        let rig = NativeRig()
        rig.matrix = SynthMatrix(id: 1, sources: ["Amp", "Env 2", "Env 3", "LFO 1", "LFO 2", "Velocity", "Note", "Pitch Bend",
                                                  "Pressure", "Mod Wheel", "Random"], rows: [])
        rig.push()
        rig.editor.setModAssign(true)
        XCTAssertTrue(rig.editor.modAssignActive)
        XCTAssertEqual(rig.editor.knobTouched(0, erase: false), .handled)    // Main knob 1: Osc 1 Pos
        XCTAssertTrue(rig.editor.modPad(printed: 3, erase: false, page: 0))
        let add = try XCTUnwrap(rig.last("synth.matrix"))
        XCTAssertEqual(add["op"] as? String, "add")
        XCTAssertEqual(add["param"] as? Int, rig.index("Osc 1 Pos"))
        XCTAssertEqual(add["source"] as? Int, 3)
        XCTAssertEqual(add["amount"] as? Double, 0.5)

        rig.matrix?.rows = [SynthMatrix.Row(target: "Osc 1 Pos", amounts: [3: 0.5])]
        rig.push()
        XCTAssertEqual(rig.editor.padLight(printed: 3, page: 0).1, .bright)
        XCTAssertTrue(rig.editor.knobTurned(0, delta: 10, span: 127, fine: false))
        let set = try XCTUnwrap(rig.last("synth.matrix"))
        XCTAssertEqual(set["op"] as? String, "set")
        XCTAssertEqual(set["row"] as? Int, 0)
        XCTAssertEqual(try XCTUnwrap(set["amount"] as? Double), 0.6, accuracy: 1e-9)
        let view = rig.editor.view(rows: [])
        XCTAssertEqual(view.chips[3].label, "LFO 1")
        XCTAssertTrue(view.chips[3].routed)
        XCTAssertEqual(view.modPages, 1)

        _ = rig.editor.modPad(printed: 3, erase: true, page: 0)
        XCTAssertEqual(rig.last("synth.matrix")?["amount"] as? Double, 0)
    }

    func testDriftModAssignUsesTheTargetsOwnSlotsFirst() throws {
        let rig = NativeRig(cls: "Drift")
        let sources = ["None", "Env 1", "Env 2", "LFO", "Key", "Velocity"]
        for slot in ["LP Mod Src 1", "LP Mod Src 2", "Mod Source 1", "Mod Source 2", "Mod Source 3"] {
            rig.options["p\(rig.index(slot))"] = sources
            rig.watch(slot, norm: 0, text: "None")
        }
        for dest in ["Mod Dest 1", "Mod Dest 2", "Mod Dest 3"] {
            rig.options["p\(rig.index(dest))"] = ["None", "LP Freq", "LP Res", "Osc 2 Detune"]
            rig.watch(dest, norm: 0, text: "None")
        }
        rig.push()
        rig.editor.selectSubpage(0)
        // Main page: knob 6 is LP Freq.
        rig.editor.setModAssign(true)
        XCTAssertEqual(rig.editor.knobTouched(5, erase: false), .handled)
        XCTAssertEqual(rig.editor.sources(), ["Env 1", "Env 2", "LFO", "Key", "Velocity"])
        _ = rig.editor.modPad(printed: 2, erase: false, page: 0)    // LFO
        let pairs = rig.pairs(rig.last("synth.set"))
        XCTAssertEqual(pairs[0], [Double(rig.index("LP Mod Src 1")), 3.0 / 5])
        XCTAssertEqual(pairs[1], [Double(rig.index("LP Mod Amt 1")), 0.75])

        // Both filter slots busy: the footer says so instead of overwriting one.
        rig.watch("LP Mod Src 1", norm: 0.6, text: "LFO")
        rig.watch("LP Mod Src 2", norm: 0.2, text: "Env 1")
        rig.push()
        rig.sent.removeAll()
        _ = rig.editor.modPad(printed: 3, erase: false, page: 0)
        XCTAssertTrue(rig.all("synth.set").isEmpty)
        XCTAssertTrue(rig.editor.view(rows: []).footer.contains("in use"))
    }

    func testSnapshotsRecallAsOneStepAndBlendSwitchesChoicesHalfWay() throws {
        let rig = NativeRig()
        let freq = rig.index("Flt 1 Freq"), type = rig.index("Flt 1 Type")
        rig.values[freq] = (0.2, 200, false)
        rig.values[type] = (0, 0, true)
        rig.editor.storeSnapshot()
        rig.settleReads()
        rig.values[freq] = (0.8, 8000, false)
        rig.values[type] = (1, 2, true)
        rig.editor.storeSnapshot()
        rig.settleReads()
        rig.sent.removeAll()
        rig.editor.recallSnapshot()
        let recall = rig.all("synth.set")
        XCTAssertFalse(recall.isEmpty)
        XCTAssertTrue(recall.allSatisfy { $0["undo"] as? Bool == true })
        XCTAssertTrue(recall.allSatisfy { (($0["values"] as? [Any])?.count ?? 0) <= NativeSynthEditor.writeChunk })

        let quarter = rig.editor.blended(0.25)
        XCTAssertEqual(try XCTUnwrap(quarter[freq]), 0.35, accuracy: 1e-9)
        XCTAssertEqual(quarter[type], 0)
        XCTAssertEqual(rig.editor.blended(0.75)[type], 1)

        // Knob 8 blends without Undo steps.
        rig.sent.removeAll()
        XCTAssertEqual(rig.editor.knobTouched(7, erase: false), .handled)
        XCTAssertTrue(rig.editor.knobTurned(7, delta: 64, span: 127, fine: false))
        rig.advance(0.1)
        XCTAssertTrue(rig.all("synth.set").allSatisfy { $0["undo"] as? Bool == false })
        XCTAssertFalse(rig.all("synth.set").isEmpty)
    }

    func testSwitchDuringPendingBlendAllowsNextDeviceToBlend() {
        let rig = NativeRig()
        let freq = rig.index("Flt 1 Freq")
        func blend() {
            rig.settleReads()
            for value in [0.2, 0.8] {
                rig.values[freq] = (value, value, false)
                rig.editor.storeSnapshot()
                rig.settleReads()
            }
            rig.editor.recallSnapshot()
            rig.sent.removeAll()
            XCTAssertTrue(rig.editor.knobTurned(7, delta: 64, span: 127, fine: false))
        }
        blend()
        rig.device.id = 2
        rig.push()
        rig.advance(0.1)
        XCTAssertTrue(rig.all("synth.set").isEmpty)
        blend()
        rig.advance(0.1)
        XCTAssertEqual(rig.all("synth.set").count, 1)
    }

    func testVariationLeavesChoicesPitchAndLevelsAlone() throws {
        let rig = NativeRig()
        rig.editor.stepSection(1)    // Osc 1: Pos, Effects, Gain, Transp, Detune, Pan, On
        rig.values[rig.index("Osc 1 On")] = (1, 1, true)
        rig.editor.randomizeSection()
        rig.settleReads()
        let changed = Set(rig.pairs(rig.last("synth.set")).map { Int($0[0]) })
        XCTAssertTrue(changed.contains(rig.index("Osc 1 Pos")))
        for kept in ["Osc 1 Transp", "Osc 1 On", "Osc 1 Pitch"] {
            XCTAssertFalse(changed.contains(rig.index(kept)), kept)
        }
        XCTAssertEqual(rig.last("synth.set")?["undo"] as? Bool, true)
    }

    func testSaveWritesLiveValuesByNameAndNamesTheDevice() throws {
        let rig = NativeRig()
        rig.device.props = ["filter_routing": 1]
        rig.matrix = SynthMatrix(id: 1, sources: ["Amp"], rows: [.init(target: "Osc 1 Pos", amounts: [0: -0.25])])
        rig.push()
        rig.editor.askName = { _, answer in answer("Glass Keys") }
        rig.editor.save()
        rig.settleReads()
        let patch = try rig.editor.store.load("InstrumentVector", name: "Glass Keys")
        XCTAssertEqual(patch.values["Flt 1 Freq"], Double(rig.index("Flt 1 Freq")))
        XCTAssertNil(patch.values["Device On"])
        XCTAssertEqual(patch.props, ["filter_routing": 1])
        XCTAssertEqual(patch.matrix, ["Osc 1 Pos": ["0": -0.25]])
        XCTAssertEqual(rig.last("synth.rename")?["name"] as? String, "Glass Keys")
    }

    func testSaveCancelsWhenDeviceChangesDuringNaming() throws {
        let rig = NativeRig()
        rig.settleReads()
        var answer: ((String?) -> Void)?
        rig.editor.askName = { _, callback in answer = callback }
        rig.editor.save()
        let submit = try XCTUnwrap(answer)

        let other = NativeRig(cls: "Drift", id: 2, track: "Bass")
        rig.device = other.device
        rig.names = other.names
        rig.values = other.values
        rig.push()
        rig.settleReads()
        rig.sent.removeAll()
        submit("Glass Keys")
        rig.settleReads()

        XCTAssertNil(rig.last("synth.read"))
        XCTAssertNil(rig.last("synth.rename"))
        XCTAssertFalse(rig.editor.store.exists("Drift", name: "Glass Keys"))
        XCTAssertFalse(rig.editor.store.exists("InstrumentVector", name: "Glass Keys"))
    }

    func testNewSynthMenuLoadsAPatchOntoTheFreshDevice() throws {
        let rig = NativeRig()
        try rig.editor.store.save(NativePatch(cls: "Drift", name: "Warm", values: ["LP Freq": 440, "Volume": -6, "Gone": 1],
                                              props: ["voice_mode_index": 1]))
        var shown = [String]()
        rig.editor.showDevicePage = { shown.append("Device") }
        rig.editor.openLauncher()
        XCTAssertTrue(rig.editor.launcherOpen)
        XCTAssertEqual(rig.editor.view(rows: []).menuRows.count, 10)
        rig.editor.menuMove(1)    // Drift
        rig.editor.menuPush()
        XCTAssertEqual(rig.editor.view(rows: []).menuRows.map(\.title), ["Init", "Warm", "Browse presets…"])
        rig.editor.menuMove(1)
        rig.editor.menuPush()
        XCTAssertFalse(rig.editor.launcherOpen)
        XCTAssertEqual(shown, ["Device"])
        let insert = try XCTUnwrap(rig.last("synth.insert"))
        XCTAssertEqual(insert["cls"] as? String, "Drift")
        let token = try XCTUnwrap(insert["token"] as? Int)

        // Live reports the load, then the fresh Drift with its names.
        rig.push(load: SynthLoadStatus(token: token, status: "done", id: 9))
        rig.sent.removeAll()
        let drift = NativeRig.liveNames("Drift")
        rig.names = drift
        rig.device = NativeSynthDevice(id: 9, cls: "Drift", track: "Keys", position: 0, count: drift.count, layout: "L-Drift", names: drift)
        rig.push()
        let writes = try XCTUnwrap(rig.last("synth.set"))
        XCTAssertEqual(writes["raw"] as? Bool, true)
        XCTAssertEqual(writes["deviceId"] as? Int, 9)
        XCTAssertEqual(Set(rig.pairs(writes).map { Int($0[0]) }), [drift.firstIndex(of: "LP Freq")!, drift.firstIndex(of: "Volume")!])
        XCTAssertEqual(rig.last("synth.prop")?["name"] as? String, "voice_mode_index")
        XCTAssertTrue(rig.editor.view(rows: []).footer.contains("1 unknown parameter"))
    }

    func testMappedKnobsAreRefusedAndFailedLoadsExplainThemselves() throws {
        let rig = NativeRig()
        rig.device.disabled = [rig.index("Osc 1 Pos")]
        rig.push()
        XCTAssertEqual(rig.editor.knobTouched(0, erase: false), .handled)
        XCTAssertEqual(rig.editor.view(rows: []).tiles[0].value, "Mapped")
        XCTAssertTrue(rig.editor.knobTurned(0, delta: 3, span: 127, fine: false))

        rig.editor.openLauncher()
        rig.editor.menuPush()
        rig.editor.menuPush()    // Wavetable › Init
        let token = try XCTUnwrap(rig.last("synth.insert")?["token"] as? Int)
        rig.push(load: SynthLoadStatus(token: token, status: "failed", message: "Select an unfrozen MIDI track"))
        let view = rig.editor.view(rows: [])
        XCTAssertEqual(view.footer, "Select an unfrozen MIDI track")
        XCTAssertTrue(view.footerWarning)
    }

    func testStateFieldsDecodeFromTheWire() throws {
        let json = """
        {"synth": {"id": 3, "cls": "Drift", "kind": "Drift", "count": 76, "layout": "abc", "names": ["Device On"], "scope": "device",
                   "props": {"voice_mode_index": 1}, "disabled": [4], "sample": null, "actions": []},
         "synthValues": {"id": 3, "values": [[2, 0.5, "1.2 kHz"]]},
         "synthOptions": {"id": 3, "options": {"p2": ["A", "B"]}},
         "synthMatrix": {"id": 3, "sources": ["Amp"], "rows": [["Osc 1 Pos", [[0, 0.25]]]]},
         "synthRead": {"token": 1, "start": 1, "id": 3, "values": [0.5], "raw": [440.0], "quantized": [0], "total": 76},
         "synthLoad": {"token": 2, "status": "done", "message": "", "id": 3}}
        """
        let state = try JSONDecoder().decode(LiveState.self, from: Data(json.utf8))
        XCTAssertEqual(state.synth?.props, ["voice_mode_index": 1])
        XCTAssertEqual(state.synthValues?.values.first?.text, "1.2 kHz")
        XCTAssertEqual(state.synthMatrix?.rows.first?.amounts, [0: 0.25])
        XCTAssertEqual(state.synthRead?.raw, [440])
        XCTAssertEqual(state.synthLoad?.id, 3)
    }
}
