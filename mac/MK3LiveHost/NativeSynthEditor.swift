import ControlLink
import Foundation
import MK3Kit
import NativeSynthKit
import PanelKit

/// The Device page as an editor for Live's own synths (Wavetable, Drift, Meld, Operator, Analog, Collision, Tension,
/// Electric, Simpler, Drum Sampler), the way `PigmentsEditor` edits Pigments: sections of pages of eight knobs, a
/// Structure menu of the synth's choices on D8, SAMPLING to assign modulation (Wavetable's matrix, Drift's slots),
/// snapshots on MACRO, VARIATION and SHIFT+FILE to save an MK3 patch.
///
/// Every edit goes straight to the device, so Live's Undo history covers it; nothing is ever rebuilt. Commands carry
/// parameter indices, never names: Host -> Live lines are capped at 8,192 bytes.
final class NativeSynthEditor: SoundEditor {
    // MARK: - Wiring

    var send: (String, [String: Any]) -> Void = { _, _ in }
    var onChange: () -> Void = {}
    var schedule: (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    var now: () -> Date = Date.init
    var random: () -> Double = { Double.random(in: 0..<1) }
    var askName: ((String, @escaping (String?) -> Void) -> Void)?
    /// The New synth menu switches to the Device page once it asked Live for a device.
    var showDevicePage: () -> Void = {}
    /// "Browse presets…": Live's browser on the synth's presets.
    var openBrowser: (String) -> Void = { _ in }
    var layouts: NativeLayoutFile?
    var store = NativePatchStore()

    static let order = ["InstrumentVector", "Drift", "InstrumentMeld", "Operator", "UltraAnalog", "Collision", "StringStudio",
                        "LoungeLizard", "OriginalSimpler", "DrumCell"]
    static let kinds = ["InstrumentVector": "Wavetable", "Drift": "Drift", "InstrumentMeld": "Meld", "Operator": "Operator",
                        "UltraAnalog": "Analog", "Collision": "Collision", "StringStudio": "Tension", "LoungeLizard": "Electric",
                        "OriginalSimpler": "Simpler", "DrumCell": "Drum Sampler"]
    static let readChunk = 128
    static let writeChunk = 64
    static let maxWatch = 48
    static let blendInterval: TimeInterval = 0.06
    static let auditionDelay: TimeInterval = 0.15

    init(layouts: NativeLayoutFile? = NativeLayoutFile.bundled()) {
        self.layouts = layouts
    }

    // MARK: - What Live reports

    private(set) var device: NativeSynthDevice?
    private var namesByLayout = [String: [String]]()
    private var boundKey = ""
    private(set) var bound: BoundSynth?
    private var watched = [Int: SynthValues.Watched]()
    private var options = [String: [String]]()
    private var matrix: SynthMatrix?
    private var rows = [ControlPage.Row]()
    private var pageBanks: [String]?
    private var pageMode: String?

    // MARK: - Editor state

    private struct Place {
        var section: String?
        var subpages = [String: Int]()
    }
    private var places = [String: Place]()
    private var placeKey = ""
    private var place = Place()

    /// The last touched knob: what SAMPLING routes to and its pads light for.
    private(set) var target: (knob: Int, index: Int)?
    private var modHeld = false
    private var activeSource: Int?
    private var amountRemainder = 0.0

    private struct Picker {
        var item: BoundSynth.Menu
        var options: [String]
        var index: Int
        var original: Int
        var auditioned: Bool
    }
    private struct Menu {
        var index = 0
        var picker: Picker?
    }
    private var menu: Menu?
    private var auditionToken = 0

    /// The New synth menu (SHIFT+PLUG-IN): level 0 lists the synths, level 1 a synth's Init, patches and presets.
    private final class Launcher {
        var patches: [[String]]?
        var index = 0
        var cls: String?
        var items = [String]()
        var parentIndex = 0
    }
    private var launcher: Launcher?
    private var loadToken = 0
    private var pendingLoad: (token: Int, cls: String, patch: NativePatch?)?
    private var pendingRecall: (id: Int, patch: NativePatch)?

    private var message: (text: String, until: Date, warning: Bool)?

    private struct Snapshot {
        var values: [Int: Double]
        var quantized: Set<Int>
        var props: [String: Double]
    }
    private struct Session {
        var key = ""
        var baseline: [Int: Double]?
        var baselinePending = false
        var snapshots: [Snapshot?] = [nil, nil]
        var nextStore = 0
        var lastRecalled: Int?
    }
    private var session = Session()
    private var blendOpen = false
    private var blendFraction = 0.0
    private var pendingBlend: UUID?
    private var blendToken = 0

    private struct BankRequest: Equatable {
        var key: String
        var scope: String
        var indices: [Int?]
        var title: String
        var watch: [Int]
        var knownLayout: String?
    }
    private var sentBank: BankRequest?
    private var sentBankAt = Date.distantPast

    private var readToken = 0
    private var pendingRead: Read?
    private var readQueue = [(Read.Result?) -> Void]()
    struct Read {
        typealias Result = (norms: [Int: Double], raws: [Int: Double], quantized: Set<Int>)
        var token: Int
        var id: Int
        var next: Int
        var total: Int
        var norms = [Int: Double]()
        var raws = [Int: Double]()
        var quantized = Set<Int>()
        var completion: (Result?) -> Void
    }

    // MARK: - Session

    func reset() {
        device = nil
        bound = nil
        boundKey = ""
        watched = [:]
        options = [:]
        matrix = nil
        rows = []
        menu = nil
        launcher = nil
        modHeld = false
        target = nil
        sentBank = nil
        pendingRead = nil
        readQueue = []
        pendingLoad = nil
        pendingRecall = nil
        session = Session()
        pendingBlend = nil
        blendToken += 1
        blendOpen = false
    }

    // MARK: - Activity

    var isActive: Bool { device?.scope == "device" && bound != nil }
    var hasDevice: Bool { device != nil }
    var modAssignActive: Bool { isActive && modHeld && bound?.mod != nil }
    var menuOpen: Bool { menu != nil || launcher != nil }
    var launcherOpen: Bool { launcher != nil }
    var hasMK3State: Bool { isActive }
    var guideName: String { device.map { Self.kinds[$0.cls] ?? $0.kind } ?? "Synth" }
    var d8Highlighted: Bool { menuOpen }

    // MARK: - Live state

    func receive(device next: NativeSynthDevice?, values: SynthValues? = nil, options nextOptions: SynthOptions? = nil,
                 matrix nextMatrix: SynthMatrix? = nil, read: SynthReadResult? = nil, load: SynthLoadStatus? = nil) {
        receiveLoad(load)
        receiveRead(read)
        let previousID = device?.id
        device = next
        guard let next else {
            if previousID != nil { menu = nil; modHeld = false }
            bound = nil
            boundKey = ""
            return
        }
        if !next.names.isEmpty { namesByLayout[next.layout] = next.names }
        if previousID != next.id {
            menu = nil
            target = nil
            activeSource = nil
            watched = [:]
            options = [:]
            matrix = nil
            blendOpen = false
        }
        if let values, values.id == next.id {
            watched = Dictionary(values.values.map { ($0.index, $0) }, uniquingKeysWith: { _, b in b })
        }
        if let nextOptions, nextOptions.id == next.id { options = nextOptions.options }
        matrix = nextMatrix?.id == next.id ? nextMatrix : nil
        rebind()
        recallIfReady()
        syncBank()
    }

    /// The Device page (or pads' sound page) Live shows: its rows carry the bound knobs' values and Live's text.
    func receive(page: ControlPage?) {
        rows = page?.rows ?? []
        pageBanks = page?.banks
        pageMode = page?.mode
        // Live drops a bank whose device changed under it; ask again once the page shows something else.
        if let sent = sentBank, sent.scope == "device", pageMode == "Device", !sent.indices.isEmpty,
           pageBanks?.first != sent.title, now().timeIntervalSince(sentBankAt) > 1 {
            sentBank = nil
            syncBank()
        }
    }

    private static func placeKey(of device: NativeSynthDevice) -> String {
        "\(device.track)|\(device.rack)|\(device.chain)|\(device.position)|\(device.cls)"
    }

    private func rebind() {
        guard let device else { return }
        guard let names = namesByLayout[device.layout] else {
            bound = nil
            boundKey = ""
            return
        }
        let key = "\(device.id)|\(device.layout)"
        if key != boundKey {
            bound = NativeLayoutBinder.bind(cls: device.cls, layout: layouts?.devices[device.cls], names: names)
            boundKey = key
        }
        let newPlace = Self.placeKey(of: device)
        if newPlace != placeKey {
            if !placeKey.isEmpty { places[placeKey] = place }
            placeKey = newPlace
            place = places[newPlace] ?? Place()
        }
        let sessionKey = "\(device.id)"
        if session.key != sessionKey {
            pendingBlend = nil
            blendToken += 1
            session = Session(key: sessionKey)
            requestBaseline()
        }
    }

    // MARK: - Navigation

    /// Sections shown now: a section with a visibility rule (Simpler's Slice) only while it applies.
    var sections: [BoundSynth.Section] {
        (bound?.sections ?? []).filter { section in
            guard let rule = section.showWhen else { return true }
            guard let text = watched[rule.index]?.text else { return false }
            return rule.values.contains { text.localizedCaseInsensitiveContains($0) }
        }
    }

    var sectionIndex: Int {
        let all = sections
        return all.firstIndex { $0.id == place.section } ?? 0
    }

    var currentSection: BoundSynth.Section? {
        let all = sections
        return all.isEmpty ? nil : all[min(sectionIndex, all.count - 1)]
    }

    var subpageIndex: Int {
        guard let section = currentSection else { return 0 }
        return min(place.subpages[section.id] ?? 0, max(0, section.pages.count - 1))
    }

    var currentPage: BoundSynth.Page? {
        guard let section = currentSection, section.pages.indices.contains(subpageIndex) else { return nil }
        return section.pages[subpageIndex]
    }

    private func navigated() {
        menu = nil
        target = nil
        places[placeKey] = place
        syncBank()
        onChange()
    }

    func stepSection(_ delta: Int) {
        guard isActive, launcher == nil else { return }
        let all = sections
        guard !all.isEmpty else { return }
        let next = max(0, min(all.count - 1, sectionIndex + delta))
        place.section = all[next].id
        navigated()
    }

    /// SHIFT + arrows: the first section of the previous or next group.
    func stepGroup(_ delta: Int) {
        guard isActive, launcher == nil, let section = currentSection else { return }
        let all = sections
        var groups: [String] = []
        for s in all where !groups.contains(s.group) { groups.append(s.group) }
        guard let at = groups.firstIndex(of: section.group) else { return }
        let next = max(0, min(groups.count - 1, at + delta))
        place.section = all.first { $0.group == groups[next] }?.id
        navigated()
    }

    func selectSubpage(_ index: Int) {
        guard isActive, launcher == nil, let section = currentSection, section.pages.indices.contains(index) else { return }
        place.section = section.id
        place.subpages[section.id] = index
        navigated()
    }

    // MARK: - Bank

    /// Indices whose values and choices the drawings, menus, visibility rules and mod assign need.
    private func watchList() -> [Int] {
        guard let bound else { return [] }
        var list: [Int] = []
        func add(_ i: Int?) { if let i, i > 0, !list.contains(i) { list.append(i) } }
        if let section = currentSection {
            section.drawing?.params.values.sorted().forEach(add)
            section.drawing?.bars.forEach(add)
            section.menuIndices.forEach(add)
        }
        for section in bound.sections { add(section.showWhen?.index) }
        if bound.mod == "drift" { Self.driftSlotNames.forEach { add(bound.index(named: $0)) } }
        currentPage?.indices.forEach(add)
        return Array(list.prefix(Self.maxWatch))
    }

    private func desiredBank() -> BankRequest? {
        guard let device, let bound else { return nil }
        let known = namesByLayout[device.layout] != nil ? device.layout : nil
        if device.scope == "sound" {
            // The pads' Sound Knobs: Ableton's own Main bank (Meld: its first section).
            guard let first = bound.sections.first(where: { !$0.isMore }), let page = first.pages.first else { return nil }
            return BankRequest(key: "\(device.id)", scope: "sound", indices: page.indices, title: "Main",
                               watch: [], knownLayout: known)
        }
        guard let section = currentSection, let page = currentPage else { return nil }
        let title = String((section.pages.count > 1 ? "\(section.title) \(subpageIndex + 1)" : section.title).prefix(14))
        return BankRequest(key: "\(device.id)", scope: device.scope, indices: page.indices, title: title, watch: watchList(),
                           knownLayout: known)
    }

    func syncBank() {
        guard let wanted = desiredBank() else {
            if let device, namesByLayout[device.layout] == nil, sentBank?.key != "\(device.id)|names" {
                // Names come with the state until Live hears we know the layout: ask for them with an empty bank.
                sentBank = BankRequest(key: "\(device.id)|names", scope: device.scope, indices: [], title: "", watch: [],
                                       knownLayout: nil)
                sentBankAt = now()
                send("synth.bind", ["scope": device.scope, "indices": [Any](), "title": "", "watch": [Any]()])
            }
            return
        }
        guard wanted != sentBank else { return }
        sentBank = wanted
        sentBankAt = now()
        var fields: [String: Any] = [
            "scope": wanted.scope, "indices": wanted.indices.map { $0 as Any? ?? NSNull() }, "title": wanted.title,
            "watch": wanted.watch,
        ]
        if let known = wanted.knownLayout { fields["knownLayout"] = known }
        send("synth.bind", fields)
    }

    private func targeted(_ fields: [String: Any]) -> [String: Any] {
        var fields = fields
        if let id = device?.id { fields["deviceId"] = id }
        return fields
    }

    // MARK: - Bulk reads

    func readAll(_ completion: @escaping (Read.Result?) -> Void) {
        guard let device, device.count > 1 else { return completion(nil) }
        if pendingRead != nil {
            readQueue.append(completion)
            return
        }
        readToken += 1
        pendingRead = Read(token: readToken, id: device.id, next: 1, total: device.count, completion: completion)
        requestChunk()
    }

    private func requestChunk() {
        guard let read = pendingRead else { return }
        send("synth.read", ["token": read.token, "start": read.next, "count": min(Self.readChunk, read.total - read.next),
                            "deviceId": read.id])
    }

    private func receiveRead(_ result: SynthReadResult?) {
        guard let result, var read = pendingRead, result.token == read.token, result.start == read.next else { return }
        for (offset, norm) in result.values.enumerated() {
            let index = result.start + offset
            read.norms[index] = norm
            read.raws[index] = result.raw.indices.contains(offset) ? result.raw[offset] : norm
            if result.quantized.indices.contains(offset), result.quantized[offset] != 0 { read.quantized.insert(index) }
        }
        read.next = result.start + result.values.count
        if result.total > 0 { read.total = result.total }
        if result.values.isEmpty || read.next >= read.total {
            finishRead((read.norms, read.raws, read.quantized))
        } else {
            readToken += 1
            read.token = readToken
            pendingRead = read
            requestChunk()
        }
    }

    private func finishRead(_ result: Read.Result?) {
        let completion = pendingRead?.completion
        pendingRead = nil
        completion?(result)
        if !readQueue.isEmpty {
            let next = readQueue.removeFirst()
            readAll(next)
        }
    }

    private func requestBaseline() {
        guard !session.baselinePending else { return }
        session.baselinePending = true
        let key = session.key
        readAll { [weak self] result in
            guard let self, self.session.key == key else { return }
            self.session.baselinePending = false
            self.session.baseline = result?.norms
        }
    }

    // MARK: - Knobs

    private func index(at knob: Int) -> Int? {
        guard let page = currentPage, page.indices.indices.contains(knob) else { return nil }
        return page.indices[knob]
    }

    private func isDisabled(_ index: Int) -> Bool { device?.disabled.contains(index) == true }

    private func name(_ index: Int) -> String {
        guard let names = bound?.names, names.indices.contains(index) else { return "" }
        return names[index]
    }

    func knobTouched(_ knob: Int, erase: Bool) -> PigmentsEditor.KnobTouch {
        guard isActive, launcher == nil else { return .gesture }
        if blendOpen && knob == 7 && !modHeld {
            scheduleBlendClose()
            return .handled
        }
        guard let index = index(at: knob) else {
            if modHeld { target = nil }
            return .handled
        }
        if target?.index != index { activeSource = nil }
        target = (knob, index)
        amountRemainder = 0
        if modHeld { pickActiveSource(); return .handled }
        if isDisabled(index) {
            flash("\(name(index)) is mapped to a Macro or automated", warning: true)
            return .handled
        }
        if erase {
            resetKnob(index)
            return .handled
        }
        return .gesture
    }

    private func resetKnob(_ index: Int) {
        guard let value = session.baseline?[index] else {
            flash("Nothing to reset to yet")
            return
        }
        send("synth.set", targeted(["values": [[index, value]]]))
        flash("\(name(index)) reset")
    }

    func knobTurned(_ knob: Int, delta: Int, span: Int, fine: Bool) -> Bool {
        guard isActive, launcher == nil else { return false }
        if blendOpen && knob == 7 {
            turnBlend(delta: delta, span: span)
            return true
        }
        guard let index = index(at: knob) else { return true }
        if modHeld && bound?.mod != nil {
            if target?.index != index {
                target = (knob, index)
                activeSource = nil
                pickActiveSource()
            }
            amountRemainder += Double(delta) * 127 / Double(max(1, span))
            let steps = Int(amountRemainder)
            if steps != 0 {
                amountRemainder -= Double(steps)
                nudgeAmount(steps: steps, fine: fine)
            }
            return true
        }
        return isDisabled(index)
    }

    // MARK: - Structure menu

    private func choices(for item: BoundSynth.Menu) -> [String] {
        switch item {
        case .param(_, let index, _): return options["p\(index)"] ?? []
        case .prop(_, let name): return options[name] ?? []
        case .action: return []
        }
    }

    private func currentChoice(for item: BoundSynth.Menu) -> Int? {
        switch item {
        case .param(_, let index, _):
            let list = choices(for: item)
            guard let w = watched[index] else { return nil }
            if let at = list.firstIndex(of: w.text) { return at }
            return list.count > 1 ? Int((w.norm * Double(list.count - 1)).rounded()) : nil
        case .prop(_, let name):
            return device?.props[name].map { Int($0) }
        case .action:
            return nil
        }
    }

    private func detail(for item: BoundSynth.Menu) -> String {
        switch item {
        case .param(_, let index, _):
            return watched[index]?.text ?? "…"
        case .prop(_, let name):
            let list = choices(for: item)
            guard let value = device?.props[name] else { return "—" }
            let i = Int(value)
            return list.indices.contains(i) ? list[i] : String(i)
        case .action(_, let name):
            if device?.cls == "OriginalSimpler", device?.sample == nil, ["crop", "reverse"].contains(name) { return "No sample" }
            return "Push"
        }
    }

    private var menuItems: [BoundSynth.Menu] { currentSection?.menu ?? [] }

    func d8(shift: Bool) {
        if launcher != nil { launcher = nil; onChange(); return }
        guard isActive else { return }
        if menu?.picker != nil { menuBack(); return }
        if menu != nil { closeMenu(); return }
        guard !menuItems.isEmpty else {
            flash("No choices in \(currentSection?.title ?? "this section")")
            onChange()
            return
        }
        menu = Menu()
        onChange()
    }

    /// The 4-D push opens Structure; SHIFT+push still drills into a Rack (PageControls leaves that alone).
    func encoderPush() {
        if launcher != nil { menuPush(); return }
        guard isActive else { return }
        if menu == nil { d8(shift: false) } else { menuPush() }
    }

    func closeMenu() {
        if let picker = menu?.picker, picker.auditioned, picker.index != picker.original { apply(picker.item, choice: picker.original) }
        menu = nil
        launcher = nil
        onChange()
    }

    func menuBack() {
        if let launcher {
            if launcher.cls != nil {
                launcher.cls = nil
                launcher.index = launcher.parentIndex
            } else {
                self.launcher = nil
            }
            onChange()
            return
        }
        guard var current = menu else { return }
        if let picker = current.picker {
            // Leaving an auditioned list puts the original back.
            if picker.auditioned, picker.index != picker.original { apply(picker.item, choice: picker.original) }
            current.picker = nil
            menu = current
        } else {
            menu = nil
        }
        onChange()
    }

    func menuMove(_ delta: Int) {
        if let launcher {
            let count = launcher.cls == nil ? Self.order.count : launcher.items.count
            launcher.index = max(0, min(count - 1, launcher.index + delta))
            onChange()
            return
        }
        guard var current = menu else { return }
        if var picker = current.picker {
            picker.index = max(0, min(picker.options.count - 1, picker.index + delta))
            if case .param(_, _, true) = picker.item {
                picker.auditioned = true
                auditionToken += 1
                let token = auditionToken
                let item = picker.item
                let choice = picker.index
                // Turning through 100 wavetables would queue 100 loads: send the one it rests on.
                schedule(Self.auditionDelay) { [weak self] in
                    guard let self, self.auditionToken == token else { return }
                    self.apply(item, choice: choice)
                }
            }
            current.picker = picker
        } else {
            current.index = max(0, min(menuItems.count - 1, current.index + delta))
        }
        menu = current
        onChange()
    }

    func menuPush() {
        if launcher != nil { launcherPush(); return }
        guard var current = menu else { return }
        if let picker = current.picker {
            auditionToken += 1
            if !picker.auditioned || picker.index != currentChoice(for: picker.item) { apply(picker.item, choice: picker.index) }
            current.picker = nil
            menu = current
            flash("\(picker.item.title): \(picker.options.indices.contains(picker.index) ? picker.options[picker.index] : "")")
            onChange()
            return
        }
        let items = menuItems
        guard items.indices.contains(current.index) else { return }
        let item = items[current.index]
        if case .action(let title, let name) = item {
            send("synth.action", targeted(["name": name]))
            flash(title)
            onChange()
            return
        }
        let list = choices(for: item)
        guard !list.isEmpty else {
            flash("Live gives no choices for \(item.title)")
            onChange()
            return
        }
        let at = currentChoice(for: item) ?? 0
        current.picker = Picker(item: item, options: list, index: at, original: at, auditioned: false)
        menu = current
        onChange()
    }

    private func apply(_ item: BoundSynth.Menu, choice: Int) {
        switch item {
        case .param(_, let index, _):
            let count = choices(for: item).count
            let norm = count > 1 ? Double(choice) / Double(count - 1) : 0
            send("synth.set", targeted(["values": [[index, norm]]]))
        case .prop(_, let name):
            send("synth.prop", targeted(["name": name, "value": choice]))
        case .action(_, let name):
            send("synth.action", targeted(["name": name]))
        }
    }

    // MARK: - New synth menu

    func openLauncher() {
        menu = nil
        let current = Launcher()
        launcher = current
        DispatchQueue.global(qos: .userInitiated).async { [weak self, weak current, store] in
            let patches = Self.order.map(store.list)
            DispatchQueue.main.async { [weak self, weak current] in
                guard let self, let current, self.launcher === current else { return }
                current.patches = patches
                if current.cls == nil { self.onChange() }
            }
        }
        onChange()
    }

    private func launcherPush() {
        guard let current = launcher else { return }
        guard let cls = current.cls else {
            let cls = Self.order[current.index]
            current.parentIndex = current.index
            current.cls = cls
            // An immediate push may beat the scan. Resolve just that folder and
            // freeze the visible choices so a late completion cannot shift selection.
            let names = current.patches?[current.index] ?? store.list(cls)
            current.items = ["Init"] + names + ["Browse presets…"]
            current.index = 0
            onChange()
            return
        }
        let item = current.items[current.index]
        let kind = Self.kinds[cls] ?? cls
        launcher = nil
        if item == "Browse presets…" {
            openBrowser(kind)
            onChange()
            return
        }
        var patch: NativePatch?
        if item != "Init" {
            do { patch = try store.load(cls, name: item) } catch {
                flash("Couldn't open \(item)", warning: true)
                onChange()
                return
            }
        }
        loadToken += 1
        pendingLoad = (loadToken, cls, patch)
        send("synth.insert", ["cls": cls, "token": loadToken])
        flash("Loading \(patch?.name ?? kind)…", seconds: 6)
        showDevicePage()
        onChange()
    }

    private func receiveLoad(_ status: SynthLoadStatus?) {
        guard let status, let pending = pendingLoad, status.token == pending.token, status.status != "pending" else { return }
        pendingLoad = nil
        if status.status == "done" {
            if let patch = pending.patch, let id = status.id {
                pendingRecall = (id, patch)
                flash("Loading \(patch.name)…")
            } else {
                flash("\(Self.kinds[pending.cls] ?? pending.cls) ready")
            }
        } else {
            flash(status.message.isEmpty ? "Couldn't load \(Self.kinds[pending.cls] ?? pending.cls)" : status.message, warning: true)
        }
        onChange()
    }

    /// A patch picked in the New synth menu goes onto the fresh device once its parameter names are known.
    private func recallIfReady() {
        guard let recall = pendingRecall, let device, device.id == recall.id,
              let names = namesByLayout[device.layout] else { return }
        pendingRecall = nil
        load(recall.patch, names: names, id: device.id)
    }

    func load(_ patch: NativePatch, names: [String], id: Int) {
        let (writes, missing) = patch.writes(names: names)
        // One Undo step per chunk: Live can't hold an Undo step open across the bridge's ticks.
        for start in stride(from: 0, to: writes.count, by: Self.writeChunk) {
            let chunk = writes[start..<min(start + Self.writeChunk, writes.count)].map { [Int($0[0]) as Any, $0[1] as Any] }
            send("synth.set", ["values": chunk, "raw": true, "undo": true, "deviceId": id])
        }
        for (name, value) in patch.props.sorted(by: { $0.key < $1.key }) {
            send("synth.prop", ["name": name, "value": value, "deviceId": id])
        }
        for (target, amounts) in patch.matrix.sorted(by: { $0.key < $1.key }) {
            guard let index = names.firstIndex(of: target), index > 0 else { continue }
            for (source, amount) in amounts.sorted(by: { $0.key < $1.key }) where abs(amount) > 1e-4 {
                guard let s = Int(source) else { continue }
                send("synth.matrix", ["op": "add", "param": index, "source": s, "amount": amount, "deviceId": id])
            }
        }
        flash(missing.isEmpty ? "Loaded \(patch.name)" : "Loaded \(patch.name) · \(missing.count) unknown parameter\(missing.count == 1 ? "" : "s") skipped")
    }

    // MARK: - Mod assign

    static let driftFixed: [(targets: [String], slots: [(source: String, amount: String)])] = [
        (["LP Freq"], [("LP Mod Src 1", "LP Mod Amt 1"), ("LP Mod Src 2", "LP Mod Amt 2")]),
        (["Transpose", "Osc 1 Oct", "Osc 2 Oct", "Osc 2 Detune"], [("Pitch Mod Src 1", "Pitch Mod Amt 1"), ("Pitch Mod Src 2", "Pitch Mod Amt 2")]),
        (["Osc 1 Shape"], [("Shape Mod Src", "Osc 1 Shape Mod Amt")]),
        (["LFO Amt"], [("LFO Mod Src", "LFO Mod Amt")]),
    ]
    static let driftCustom = (1...3).map { (source: "Mod Source \($0)", amount: "Mod Matrix Amt \($0)", dest: "Mod Dest \($0)") }
    static var driftSlotNames: [String] {
        driftFixed.flatMap { $0.slots.flatMap { [$0.source, $0.amount] } } + driftCustom.flatMap { [$0.source, $0.amount, $0.dest] }
    }

    func setModAssign(_ down: Bool) {
        guard modHeld != down else { return }
        modHeld = down
        amountRemainder = 0
        if down {
            if bound?.mod == nil, isActive { flash("\(guideName) has no modulation to assign from the MK3") }
            pickActiveSource()
        }
        onChange()
    }

    /// A Drift slot: where its source and amount live, and (custom slots) its destination.
    struct DriftSlot: Equatable {
        var source: Int
        var amount: Int
        var dest: Int?
    }

    /// The Drift slots that can route to the target: its fixed slots, else the custom slots.
    func driftSlots(for targetName: String) -> [DriftSlot] {
        guard let bound else { return [] }
        if let fixed = Self.driftFixed.first(where: { $0.targets.contains(targetName) }) {
            return fixed.slots.compactMap { slot in
                guard let s = bound.index(named: slot.source), let a = bound.index(named: slot.amount) else { return nil }
                return DriftSlot(source: s, amount: a)
            }
        }
        return Self.driftCustom.compactMap { slot in
            guard let s = bound.index(named: slot.source), let a = bound.index(named: slot.amount),
                  let d = bound.index(named: slot.dest) else { return nil }
            return DriftSlot(source: s, amount: a, dest: d)
        }
    }

    private func sourceText(_ slot: DriftSlot) -> String? { watched[slot.source]?.text }

    private func isFree(_ slot: DriftSlot) -> Bool {
        guard let w = watched[slot.source] else { return false }
        let list = options["p\(slot.source)"] ?? []
        return w.norm < 1e-6 || (list.first.map { $0 == w.text } ?? false)
    }

    private func routesTarget(_ slot: DriftSlot, _ targetName: String) -> Bool {
        guard let dest = slot.dest else { return !isFree(slot) }
        return watched[dest]?.text == targetName && !isFree(slot)
    }

    /// The source list the pads show for the target: Wavetable's matrix columns, or the Drift slot's choices less "None".
    func sources(page: Int = 0) -> [String] {
        guard let bound, let target else { return bound?.mod == "wavetable" ? (matrix?.sources ?? []) : [] }
        if bound.mod == "wavetable" { return Array((matrix?.sources ?? []).prefix(16)) }
        guard bound.mod == "drift", let slot = driftSlots(for: name(target.index)).first else { return [] }
        return Array((options["p\(slot.source)"] ?? []).dropFirst().prefix(16))
    }

    private func matrixRow(for index: Int) -> Int? {
        let wanted = name(index)
        return matrix?.rows.firstIndex { $0.target == wanted }
    }

    /// Routed sources of the target and their amounts (−1…1).
    func routes() -> [(source: Int, amount: Double)] {
        guard let bound, let target else { return [] }
        if bound.mod == "wavetable" {
            guard let row = matrixRow(for: target.index), let m = matrix else { return [] }
            return m.rows[row].amounts.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        }
        let targetName = name(target.index)
        let list = sources()
        return driftSlots(for: targetName).compactMap { slot in
            guard routesTarget(slot, targetName), let text = sourceText(slot), let at = list.firstIndex(of: text) else { return nil }
            return (at, (watched[slot.amount]?.norm ?? 0.5) * 2 - 1)
        }
    }

    private func pickActiveSource() {
        let list = routes()
        if let activeSource, list.contains(where: { $0.source == activeSource }) { return }
        activeSource = list.max { abs($0.amount) < abs($1.amount) }?.source
    }

    static func amountText(_ amount: Double) -> String {
        let percent = Int((amount * 100).rounded())
        return percent > 0 ? "+\(percent)%" : "\(percent)%"
    }

    func modPad(printed: Int, erase: Bool, page: Int) -> Bool {
        guard modAssignActive, let bound else { return false }
        guard let target else {
            flash("Touch a knob first, then tap a source")
            onChange()
            return true
        }
        let list = sources(page: page)
        guard list.indices.contains(printed) else { return true }
        let source = printed
        let targetName = name(target.index)
        if bound.mod == "wavetable" {
            let row = matrixRow(for: target.index)
            let routed = row.flatMap { matrix?.rows[$0].amounts[source] } != nil
            if erase {
                guard let row, routed else { return true }
                send("synth.matrix", targeted(["op": "set", "row": row, "source": source, "amount": 0.0]))
                setMatrix(row: row, source: source, amount: 0)
                if activeSource == source { activeSource = nil }
                flash("\(list[source]) → \(targetName) removed")
            } else if routed {
                activeSource = source
            } else {
                if let row {
                    send("synth.matrix", targeted(["op": "set", "row": row, "source": source, "amount": 0.5]))
                    setMatrix(row: row, source: source, amount: 0.5)
                } else {
                    send("synth.matrix", targeted(["op": "add", "param": target.index, "source": source, "amount": 0.5]))
                }
                activeSource = source
                flash("\(list[source]) → \(targetName) +50%")
            }
            onChange()
            return true
        }
        // Drift: the target's slots.
        let slots = driftSlots(for: targetName)
        guard !slots.isEmpty else { return true }
        if slots[0].dest != nil, let dest = slots[0].dest, !(options["p\(dest)"] ?? []).contains(targetName) {
            flash("\(targetName) can't be a Drift matrix target", warning: true)
            onChange()
            return true
        }
        let sourceName = list[source]
        let routed = slots.first { routesTarget($0, targetName) && sourceText($0) == sourceName }
        if erase {
            guard let slot = routed else { return true }
            send("synth.set", targeted(["values": [[slot.source, 0.0], [slot.amount, 0.5]]]))
            if activeSource == source { activeSource = nil }
            flash("\(sourceName) → \(targetName) removed")
            onChange()
            return true
        }
        if routed != nil {
            activeSource = source
            onChange()
            return true
        }
        guard let slot = slots.first(where: isFree) else {
            flash(slots[0].dest == nil ? "Both \(targetName) slots are in use · ERASE + pad frees one" : "All three matrix slots are in use",
                  warning: true)
            onChange()
            return true
        }
        let count = (options["p\(slot.source)"] ?? []).count
        let norm = count > 1 ? Double(source + 1) / Double(count - 1) : 0
        var values: [[Any]] = [[slot.source, norm], [slot.amount, 0.75]]
        if let dest = slot.dest, let destList = options["p\(dest)"], let at = destList.firstIndex(of: targetName) {
            values.append([dest, destList.count > 1 ? Double(at) / Double(destList.count - 1) : 0])
        }
        send("synth.set", targeted(["values": values, "undo": true]))
        activeSource = source
        flash("\(sourceName) → \(targetName) +50%")
        onChange()
        return true
    }

    private func setMatrix(row: Int, source: Int, amount: Double) {
        guard var m = matrix, m.rows.indices.contains(row) else { return }
        if abs(amount) < 1e-4 { m.rows[row].amounts[source] = nil } else { m.rows[row].amounts[source] = amount }
        matrix = m
    }

    private func nudgeAmount(steps: Int, fine: Bool) {
        guard let bound, let target, let source = activeSource ?? routes().first?.source else {
            flash("Tap a source pad first")
            return
        }
        activeSource = source
        let step = Double(steps) * (fine ? 0.002 : 0.01)
        if bound.mod == "wavetable" {
            guard let row = matrixRow(for: target.index), let current = matrix?.rows[row].amounts[source] else { return }
            let next = max(-1, min(1, current + step))
            setMatrix(row: row, source: source, amount: next)
            send("synth.matrix", targeted(["op": "set", "row": row, "source": source, "amount": next]))
            return
        }
        let targetName = name(target.index)
        let list = sources()
        guard let slot = driftSlots(for: targetName).first(where: {
            routesTarget($0, targetName) && list.firstIndex(of: sourceText($0) ?? "") == source
        }), let current = watched[slot.amount] else { return }
        let next = max(0, min(1, current.norm + step / 2))
        watched[slot.amount] = SynthValues.Watched(index: slot.amount, norm: next, text: Self.amountText(next * 2 - 1))
        send("synth.set", targeted(["values": [[slot.amount, next]]]))
    }

    // MARK: - Snapshots, VARIATION, save

    func storeSnapshot() {
        guard isActive else { return }
        let slot = session.nextStore
        let key = session.key
        let props = device?.props ?? [:]
        readAll { [weak self] result in
            guard let self, self.session.key == key else { return }
            guard let result else {
                self.flash("Couldn't read the device", warning: true)
                self.onChange()
                return
            }
            self.session.snapshots[slot] = Snapshot(values: result.norms, quantized: result.quantized, props: props)
            self.session.nextStore = (slot + 1) % 2
            self.flash("Stored snapshot \(slot == 0 ? "A" : "B")")
            self.onChange()
        }
    }

    /// MACRO: snapshot A, then B. Knob 8 then blends A to B. Properties and the matrix change only on a recall.
    func recallSnapshot() {
        guard isActive else { return }
        let have = session.snapshots.indices.filter { session.snapshots[$0] != nil }
        guard !have.isEmpty else {
            flash("No snapshot yet · SHIFT + MACRO stores one")
            onChange()
            return
        }
        let next: Int
        if let last = session.lastRecalled, have.count > 1 { next = have.first { $0 != last } ?? have[0] } else { next = have[0] }
        session.lastRecalled = next
        if let snapshot = session.snapshots[next] {
            sendValues(snapshot.values, undo: true)
            for (name, value) in snapshot.props.sorted(by: { $0.key < $1.key }) where device?.props[name] != value {
                send("synth.prop", targeted(["name": name, "value": value]))
            }
        }
        blendOpen = session.snapshots[0] != nil && session.snapshots[1] != nil
        blendFraction = next == 0 ? 0 : 1
        scheduleBlendClose()
        flash("Snapshot \(next == 0 ? "A" : "B")" + (blendOpen ? " · knob 8 blends A to B" : ""))
        onChange()
    }

    private func scheduleBlendClose() {
        blendToken += 1
        let token = blendToken
        schedule(4) { [weak self] in
            guard let self, self.blendToken == token, self.blendOpen else { return }
            self.blendOpen = false
            self.onChange()
        }
    }

    private func turnBlend(delta: Int, span: Int) {
        guard session.snapshots[0] != nil, session.snapshots[1] != nil else { return }
        blendFraction = max(0, min(1, blendFraction + Double(delta) / Double(max(1, span))))
        scheduleBlendClose()
        guard pendingBlend == nil else { return }
        let request = UUID()
        pendingBlend = request
        schedule(Self.blendInterval) { [weak self] in
            guard let self, self.pendingBlend == request else { return }
            self.pendingBlend = nil
            self.sendBlend()
        }
    }

    /// Values between A and B. A quantized parameter (a wave, a filter type) switches at the halfway point; a blend
    /// sweep is not an Undo step.
    func blended(_ fraction: Double) -> [Int: Double] {
        guard let a = session.snapshots[0], let b = session.snapshots[1] else { return [:] }
        var out = [Int: Double]()
        for (index, from) in a.values {
            guard let to = b.values[index], abs(to - from) > 1e-6 else { continue }
            if a.quantized.contains(index) || b.quantized.contains(index) {
                out[index] = fraction < 0.5 ? from : to
            } else {
                out[index] = from + (to - from) * fraction
            }
        }
        return out
    }

    private func sendBlend() {
        guard isActive else { return }
        sendValues(blended(blendFraction), undo: false)
        onChange()
    }

    private func sendValues(_ values: [Int: Double], undo: Bool) {
        let sorted = values.filter { $0.key > 0 }.sorted { $0.key < $1.key }
        for start in stride(from: 0, to: sorted.count, by: Self.writeChunk) {
            let chunk = sorted[start..<min(start + Self.writeChunk, sorted.count)].map { [$0.key as Any, $0.value as Any] }
            send("synth.set", targeted(["values": chunk, "undo": undo]))
        }
    }

    /// VARIATION: new values for this section's continuous parameters, half way between now and random. Choices,
    /// switches, pitch and levels (the layout's `keep`) stay.
    func randomizeSection() {
        guard isActive, let section = currentSection, let bound else { return }
        let candidates = Set(section.indices).intersection(bound.randomizable).filter { !isDisabled($0) }
        guard !candidates.isEmpty else {
            flash("Nothing to vary in \(section.title)")
            onChange()
            return
        }
        let key = session.key
        readAll { [weak self] result in
            guard let self, self.session.key == key, let result else { return }
            var values = [Int: Double]()
            for index in candidates where !result.quantized.contains(index) {
                let current = result.norms[index] ?? 0.5
                values[index] = max(0, min(1, current + (self.random() - current) * 0.5))
            }
            self.sendValues(values, undo: true)
            self.flash("Varied \(values.count) in \(section.title) · Live's Undo takes it back")
            self.onChange()
        }
    }

    func save() {
        guard isActive, let device else { return }
        let suggested = device.name.isEmpty ? (Self.kinds[device.cls] ?? device.kind) : device.name
        let ask = askName ?? { suggested, answer in answer(suggested) }
        ask(suggested) { [weak self] name in
            guard let self, let name, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            self.writePatch(named: name.trimmingCharacters(in: .whitespaces))
        }
    }

    private func writePatch(named name: String) {
        guard let device, let bound else { return }
        let key = session.key
        let props = device.props
        let routes = matrix
        readAll { [weak self] result in
            guard let self, self.session.key == key else { return }
            guard let result else {
                self.flash("Couldn't read the device", warning: true)
                self.onChange()
                return
            }
            var values = [String: Double]()
            for (index, raw) in result.raws where index > 0 && bound.names.indices.contains(index) {
                values[bound.names[index]] = raw
            }
            var matrixByName = [String: [String: Double]]()
            for row in routes?.rows ?? [] where !row.amounts.isEmpty {
                matrixByName[row.target] = Dictionary(uniqueKeysWithValues: row.amounts.map { (String($0.key), $0.value) })
            }
            let patch = NativePatch(cls: device.cls, name: name, values: values, props: props, matrix: matrixByName)
            do {
                try self.store.save(patch)
                self.send("synth.rename", self.targeted(["name": name]))
                self.flash("Saved \(name) · SHIFT+PLUG-IN loads it")
            } catch {
                self.flash("Couldn't save \(name)", warning: true)
            }
            self.onChange()
        }
    }

    // MARK: - Results and footer

    func commandResult(_ result: CommandResult) {
        switch result.action {
        case "synth.read":
            if !result.ok, let read = pendingRead, result.fields["token"] as? Int == read.token { finishRead(nil) }
        case "synth.insert":
            if !result.ok {
                pendingLoad = nil
                flash(result.message.flatMap { $0.isEmpty ? nil : $0 } ?? "Couldn't load the synth", warning: true)
            }
        case "synth.bind":
            if !result.ok { sentBank = nil }
            fallthrough
        default:
            if !result.ok, let text = result.message, !text.isEmpty { flash(text, warning: true) }
        }
        onChange()
    }

    func loadNotice(_ text: String) {
        if pendingLoad != nil { flash(text, seconds: 4) }
    }

    func flash(_ text: String, seconds: TimeInterval = 2.5, warning: Bool = false) {
        let until = now().addingTimeInterval(seconds)
        message = (text, until, warning)
        schedule(seconds + 0.05) { [weak self] in
            guard let self, let current = self.message, current.until <= self.now() else { return }
            self.message = nil
            self.onChange()
        }
    }

    private func footer() -> (String, Bool) {
        if let message, message.until > now() { return (message.text, message.warning) }
        if pendingLoad != nil { return ("Loading…", false) }
        if let device {
            if device.nested { return ("Inside your own Rack · parameters only", false) }
            if !device.disabled.isEmpty, let page = currentPage, page.indices.contains(where: { $0.map(isDisabled) == true }) {
                return ("Mapped knobs follow the Rack's Macros", false)
            }
        }
        return ("", false)
    }

    // MARK: - Faces

    private func d8Label() -> String {
        if launcher != nil || menu != nil { return "Close" }
        return menuItems.isEmpty ? "" : "Structure"
    }

    func buttonLabels() -> [String] {
        let pages = currentSection?.pages ?? []
        return (0..<7).map { pages.indices.contains($0) ? pages[$0].title : "" } + [d8Label()]
    }

    func softLights() -> (enabled: Set<Int>, active: Int?) {
        guard let section = currentSection else { return ([], nil) }
        var enabled = Set(section.pages.indices.filter { $0 < 7 })
        if !d8Label().isEmpty { enabled.insert(7) }
        return (enabled, subpageIndex)
    }

    /// A row of Live's page is trusted for a knob only while it shows that knob's parameter.
    private func row(_ knob: Int, index: Int) -> ControlPage.Row? {
        guard rows.indices.contains(knob), rows[knob].label == name(index) else { return nil }
        return rows[knob]
    }

    private func value(_ index: Int?) -> (norm: Double, text: String)? {
        guard let index else { return nil }
        if let w = watched[index] { return (w.norm, w.text) }
        if let page = currentPage, let knob = page.indices.firstIndex(of: index), let r = row(knob, index: index) {
            return (r.norm ?? 0, r.value)
        }
        return nil
    }

    private func tile(_ knob: Int) -> PigmentsEditorView.Tile {
        guard let index = index(at: knob) else { return PigmentsEditorView.Tile() }
        let isTarget = target?.index == index
        let label = Self.shortLabel(name(index), section: currentSection?.title ?? "")
        if isDisabled(index) {
            return PigmentsEditorView.Tile(state: .hidden, label: label, value: "Mapped", target: isTarget)
        }
        let r = row(knob, index: index)
        let w = watched[index]
        var text = r?.value ?? w?.text ?? ""
        var rings: [PigmentsEditorView.Ring] = []
        if bound?.mod != nil, isTarget || modHeld {
            let list = isTarget ? routes() : []
            rings = list.map { PigmentsEditorView.Ring(color: Self.sourceColor(sources()[safe: $0.source] ?? ""), amount: ($0.amount + 1) / 2) }
            if modHeld, isTarget, let active = activeSource, let route = list.first(where: { $0.source == active }) {
                text = "\(sources()[safe: active] ?? "") \(Self.amountText(route.amount))"
            }
        }
        return PigmentsEditorView.Tile(state: .live, label: label, value: text, norm: r?.norm ?? w?.norm ?? 0,
                                       bipolar: r?.bipolar == true, target: isTarget, rings: rings)
    }

    /// "Osc 1 Transp" on the Osc 1 page reads "Transp".
    static func shortLabel(_ name: String, section: String) -> String {
        let prefixes = [section + " ", section.replacingOccurrences(of: "Filter ", with: "Flt ") + " "]
        for prefix in prefixes where name.hasPrefix(prefix) && name.count > prefix.count + 1 {
            return String(name.dropFirst(prefix.count))
        }
        return name
    }

    static func sourceColor(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.contains("lfo") { return "lfo" }
        if lower.contains("env") || lower == "amp" || lower.contains("cyc") { return "env" }
        if lower.contains("rand") || lower.contains("drift") { return "rand" }
        if lower.contains("macro") { return "macro" }
        return "key"
    }

    static func lightColor(_ name: String) -> MK3ColorGroup { PigmentsEditor.lightColor(sourceColor(name)) }

    func padLight(printed: Int, page: Int) -> (MK3ColorGroup, MK3Brightness) {
        let list = sources(page: page)
        guard list.indices.contains(printed) else { return (.off, .dim) }
        let routed = routes().contains { $0.source == printed }
        return (Self.lightColor(list[printed]), routed ? .bright : .dimFlash)
    }

    private func visualization() -> PigmentsEditorView.Visualization {
        guard let section = currentSection else { return .init() }
        guard let drawing = section.drawing else {
            let detail = currentPage.map { $0.title } ?? ""
            return .init(kind: "", title: section.title, detail: detail)
        }
        return NativeDrawingBuilder.visualization(drawing, section: section.title, value: value, matrix: matrixSummary())
    }

    private func matrixSummary() -> [String] {
        guard let bound else { return [] }
        if bound.mod == "wavetable" {
            let names = matrix?.sources ?? []
            return (matrix?.rows ?? []).filter { !$0.amounts.isEmpty }.map { row in
                row.target + " ← " + row.amounts.sorted { $0.key < $1.key }
                    .map { "\(names[safe: $0.key] ?? "?") \(Self.amountText($0.value))" }.joined(separator: ", ")
            }
        }
        if bound.mod == "drift" {
            return Self.driftCustom.compactMap { slot in
                guard let s = bound.index(named: slot.source), let d = bound.index(named: slot.dest),
                      let source = watched[s], source.norm > 1e-6 else { return nil }
                return "\(source.text) → \(watched[d]?.text ?? "?")"
            }
        }
        return []
    }

    func view(rows: [ControlPage.Row], touched: Set<Int> = [], shift: Bool = false) -> PigmentsEditorView {
        self.rows = rows
        let (text, warning) = footer()
        if let launcher {
            var view = PigmentsEditorView(groups: ["New synth"], sectionTitle: "New synth",
                                          sectionDetail: launcher.cls.map { Self.kinds[$0] ?? $0 } ?? "Live's instruments",
                                          buttonLabels: Array(repeating: "", count: 7) + ["Close"], footer: text,
                                          footerWarning: warning)
            if let cls = launcher.cls {
                view.menuTitle = "\(Self.kinds[cls] ?? cls) · onto the selected track"
                view.menuRows = launcher.items.indices.map { i in
                    PigmentsEditorView.MenuRow(title: launcher.items[i], detail: i == 0 ? "Live's default sound" : "",
                                               selected: i == launcher.index)
                }
            } else {
                view.menuTitle = "New synth · replaces the track's instrument"
                view.menuRows = Self.order.indices.map { i in
                    PigmentsEditorView.MenuRow(title: Self.kinds[Self.order[i]] ?? "",
                                               detail: launcher.patches.map { "\($0[i].count) MK3" } ?? "…",
                                               selected: i == launcher.index)
                }
            }
            view.menuHint = "Turn the 4-D to choose · push to open · tilt left goes back"
            view.d8Highlighted = true
            return view
        }
        guard let section = currentSection else { return PigmentsEditorView(footer: text, footerWarning: warning) }
        let all = sections
        var groups: [String] = []
        for s in all where !groups.contains(s.group) { groups.append(s.group) }
        var view = PigmentsEditorView(
            groups: groups, activeGroup: groups.firstIndex(of: section.group) ?? 0, sectionTitle: section.title,
            sectionDetail: "\(sectionIndex + 1) of \(all.count) · \(device.map { Self.kinds[$0.cls] ?? $0.kind } ?? "")",
            buttonLabels: buttonLabels(), activeButton: section.pages.isEmpty ? nil : subpageIndex,
            visualization: visualization(), tiles: (0..<8).map(tile), footer: text, footerWarning: warning)
        if modAssignActive {
            view.modTarget = target.map { name($0.index) }
            view.modPage = 0
            view.modPages = 1
            let list = sources()
            let routed = routes()
            view.chips = (0..<16).map { i in
                guard list.indices.contains(i) else { return PigmentsEditorView.Chip(label: "", color: "") }
                let route = routed.first { $0.source == i }
                return PigmentsEditorView.Chip(label: list[i], color: Self.sourceColor(list[i]), routed: route != nil,
                                               active: route != nil && activeSource == i,
                                               amount: route.map { Self.amountText($0.amount) } ?? "")
            }
            view.modRoutes = target == nil ? "Touch a knob to pick what to modulate"
                : routed.isEmpty ? "No routes yet · tap a pad to add one"
                : routed.map { "\(list[safe: $0.source] ?? "?") \(Self.amountText($0.amount))" }.joined(separator: " · ")
        } else if let menu {
            let items = menuItems
            view.menuTitle = "\(section.title) · Structure"
            view.menuRows = items.indices.map { i in
                PigmentsEditorView.MenuRow(title: items[i].title, detail: detail(for: items[i]),
                                           selected: menu.picker == nil && i == menu.index)
            }
            if let picker = menu.picker {
                let audition: Bool
                if case .param(_, _, true) = picker.item { audition = true } else { audition = false }
                view.menuTitle = "\(picker.item.title) · " + (audition ? "turn to hear, push to keep" : "turn to choose, push to set")
                view.menuRows = picker.options.indices.map {
                    PigmentsEditorView.MenuRow(title: picker.options[$0], selected: $0 == picker.index, staged: $0 == picker.original)
                }
                view.menuHint = audition ? "Push keeps it · tilt left or D8 puts the original back" : "Push sets it · tilt left or D8 goes back"
            } else {
                view.menuHint = "Turn the 4-D to choose · push to open · tilt left or D8 closes"
            }
        }
        view.d8Highlighted = d8Highlighted
        if blendOpen, session.snapshots[0] != nil, session.snapshots[1] != nil {
            view.blend = PigmentsEditorView.Blend(fraction: blendFraction, label: "A ◀ \(Int((blendFraction * 100).rounded()))% ▶ B")
        }
        return view
    }
}

extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// The section drawings for native synths, from the parameters' 0…1 values with Live's own value text as captions:
/// Pigments' curve mappings don't apply, so shapes are drawn from the normalised values.
enum NativeDrawingBuilder {
    typealias Lookup = (Int?) -> (norm: Double, text: String)?

    static func visualization(_ drawing: BoundSynth.Drawing, section: String, value: Lookup, matrix: [String]) -> PigmentsEditorView.Visualization {
        func v(_ key: String) -> (norm: Double, text: String)? { value(drawing.params[key]) }
        switch drawing.kind {
        case "envelope":
            let a = v("attack"), d = v("decay"), s = v("sustain"), r = v("release")
            let model = PigmentsEnvelopeModel(attack: a?.norm ?? 0.1, decay: d?.norm ?? 0.3, sustain: s?.norm ?? 1, release: r?.norm ?? 0.2)
            let detail = [("A", a), ("D", d), ("S", s), ("R", r)].compactMap { label, x in x.map { "\(label) \($0.text)" } }
                .joined(separator: " · ")
            return .init(kind: "envelope", title: section, detail: detail, drawing: .envelope(model))
        case "filter":
            let cutoff = v("cutoff"), res = v("resonance"), type = v("type")
            let typeText = type?.text ?? ""
            let model = PigmentsFilterModel(typeName: typeText, shape: shape(typeText), poles: typeText.contains("24") ? 4 : 2,
                                            cutoff: cutoff?.norm ?? 1, resonance: res?.norm ?? 0, modeName: typeText)
            let detail = [typeText, cutoff?.text ?? "", res.map { "Res \($0.text)" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            return .init(kind: "filter", title: section, detail: detail, drawing: .filter(model))
        case "lfo":
            let shape = v("shape"), rate = v("rate"), amount = v("amount")
            let model = PigmentsLFOModel(waveform: waveform(shape?.text ?? ""), rateText: rate?.text ?? "")
            let detail = [shape?.text ?? "", rate?.text ?? "", amount.map { "Amt \($0.text)" } ?? ""].filter { !$0.isEmpty }
                .joined(separator: " · ")
            return .init(kind: "lfo", title: section, detail: detail, drawing: .lfo(model))
        case "bars":
            let bars = drawing.bars.map { index -> PigmentsEngineModel.Bar in
                let x = value(index)
                return PigmentsEngineModel.Bar(label: x?.text ?? "", value: x?.norm ?? 0)
            }
            let model = PigmentsEngineModel(kind: .wavetable, position: bars.first?.value, positionLabel: bars.first?.label ?? "",
                                            bars: Array(bars.dropFirst()))
            return .init(kind: "engine", title: section, detail: bars.first?.label ?? "", drawing: .engine(model))
        case "matrix":
            let model = PigmentsModulatorModel(name: "Matrix", detail: matrix.isEmpty ? "No routes" : "\(matrix.count) routed",
                                               color: "lfo", routeCount: matrix.count, destinations: matrix)
            return .init(kind: "modulator", title: section, detail: matrix.first ?? "Hold SAMPLING to route", drawing: .modulator(model))
        case "algorithm":
            return .init(kind: "algorithm", title: section, detail: v("algorithm").map { "Algorithm \($0.text)" } ?? "")
        default:
            return .init(kind: drawing.kind, title: section, detail: "")
        }
    }

    static func shape(_ text: String) -> PigmentsFilterModel.Shape {
        let lower = text.lowercased()
        if lower.contains("high") || lower.hasPrefix("hp") { return .highpass }
        if lower.contains("band") || lower.hasPrefix("bp") { return .bandpass }
        if lower.contains("notch") { return .notch }
        if lower.contains("morph") { return .sem }
        if lower.contains("comb") { return .comb }
        if lower.contains("formant") || lower.contains("vowel") { return .formant }
        return .lowpass
    }

    /// Pigments' LFO drawing morphs sine (0) to triangle to square (1): Live's named shapes land on those points.
    static func waveform(_ text: String) -> Double {
        let lower = text.lowercased()
        if lower.contains("tri") { return 0.33 }
        if lower.contains("saw") || lower.contains("ramp") { return 0.5 }
        if lower.contains("square") || lower.contains("rect") || lower.contains("pulse") { return 1 }
        return 0
    }
}
