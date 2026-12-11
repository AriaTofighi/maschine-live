import Foundation
import MK3Kit
import PadKit
import PanelKit
import ControlLink
import PigmentsKit

/// What the editor needs from the Pigments library (`PigmentsLibrary` conforms; tests use a fake).
protocol PigmentsEditorBackend: AnyObject {
    var catalog: PigmentsCatalog? { get }
    var store: PigmentsStateStore { get }
    var structuralEditsAllowed: Bool { get }
    var installedVersion: String? { get }
    /// False while the factory presets are still being hashed: a factory id can't be resolved yet.
    var stateIndexReady: Bool { get }
    func writeScratch(archive: Data, libraryRoot: URL, boost: Set<String>,
                      completion: @escaping (Result<(parts: [String], id: String, window: PigmentsWindow), Error>) -> Void)
    func archive(for preset: PigmentsPreset) throws -> Data
    func preset(matchingRackName name: String) -> PigmentsPreset?
    func initArchive(engineType: String) -> Data?
    func saveUserPatch(name: String, archive: Data, macroNames: [String], types: [String], boost: Set<String>,
                       libraryRoot: URL) throws -> [String]
    func wavetableNames() -> [String]
    /// Sample paths relative to the Pigments sample root (`Factory/…/Name.wav`).
    func samplePaths() -> [String]
}

extension PigmentsLibrary: PigmentsEditorBackend {}

/// The Pigments editor behind the Device page and the Sound Knobs.
///
/// It owns no Live objects. Live reports the focused Pigments (`pigments`), values (`pigmentsRead`) and rebuild progress
/// (`pigmentsRebuild`); the editor answers with `pigments.bank` (which eight parameter indices the knobs drive),
/// `pigments.read`, `pigments.set` and `pigments.rebuild`. Layout, labels and staged edits stay here.
final class PigmentsEditor {
    // MARK: - Wiring

    var backend: PigmentsEditorBackend? { didSet { sampleCache = nil } }
    /// Sends a command to Live. The host points this at the bridge.
    var send: (String, [String: Any]) -> Void = { _, _ in }
    /// Something changed outside a state update (a timer, a read finishing): refresh faces and LEDs.
    var onChange: () -> Void = {}
    var libraryRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Ableton/User Library")
    var schedule: (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }
    var now: () -> Date = Date.init
    var random: () -> Double = { Double.random(in: 0..<1) }
    var datestamp: () -> String = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        return formatter.string(from: Date())
    }

    static let defaultRouteDepth = 0.5
    static let groupOrder = ["Synth", "Modulators", "FX", "Global"]
    /// Sources on the pads while SAMPLING is held: page 1 is 16 pads from the bottom left, page 2 (SHIFT) the rest.
    static let sourcePages: [[String]] = [
        ["Macro 1", "Macro 2", "Macro 3", "Macro 4", "Env VCA", "Env 2", "Env 3", "LFO 1",
         "LFO 2", "LFO 3", "Func 1", "Func 2", "Func 3", "Velo", "KBD", "MW"],
        ["AT", "EXP", "Turing", "S&H", "Binary", "Comb 1", "Comb 2", "Comb 3"]
    ]

    // MARK: - What Live reports

    private(set) var device: PigmentsDevice?
    private var deviceKey = ""
    private(set) var binding: Binding? { didSet { routeCache = nil } }
    private var bindings = [String: Binding]()
    private var macroNamesByID = [String: [String]]()
    private var lastRebuild: Int?

    /// How the knobs are laid out for one Pigments instance.
    struct Binding {
        enum Origin: Equatable {
            /// The id's state is known: the compiled window and its structure.
            case state
            /// No usable state: the default layout mapped onto Live's parameter names. `reason` says why.
            case mapped(reason: String)
        }
        var id: String?
        var origin: Origin
        var window: PigmentsWindow
        var archive: PigmentsArchive?
        var structure: PigmentsStructure?
        var boost: Set<String>
        /// Live parameter index -> catalog parameter.
        var paramAtIndex: [Int: CatalogParam]
        var macroNames: [String]

        var hasState: Bool { origin == .state && archive != nil && structure != nil }
    }

    /// The last Pigments seen on each track, for loads from the Pigments browser to replace.
    private var lastByTrack = [String: PigmentsDevice]()

    // MARK: - Editor state

    private(set) var sectionID: String?
    /// Section and subpages per Pigments instance, keyed by where it sits (track, chain, position) so a rebuild
    /// (Apply), which changes the device's id and layout, keeps the player's place.
    private var navigationByDevice = [String: (section: String?, subpages: [String: Int])]()
    private var navigationKey = ""
    private var subpages = [String: Int]()
    private struct EditSession {
        var staged = PigmentsStagedEdits()
        var target: Target?
        var activeRoute: PigmentsRouteID?
        var hiddenWanted = Set<String>()
        var amountRemainder = 0.0
    }
    private var edits = EditSession()
    private var target: Target? {
        get { edits.target }
        set { edits.target = newValue }
    }
    private(set) var staged: PigmentsStagedEdits {
        get { edits.staged }
        set { edits.staged = newValue; routeCache = nil }
    }
    private var message: (text: String, until: Date, warning: Bool)?
    private enum ConfirmAction: Equatable { case makeEditable, rebuild(RebuildKind), save }
    private struct PendingConfirm {
        let action: ConfirmAction
        let until: Date
    }
    private var pendingConfirm: PendingConfirm?

    private func confirmed(_ action: ConfirmAction) -> Bool {
        pendingConfirm?.action == action && (pendingConfirm?.until ?? .distantPast) > now()
    }
    private(set) var rebuildInFlight = false
    private var rebuildToken = 0
    private var readToken = 0
    private var pendingRebuild: [String: Any]?
    private var rebuildAttempts = 0

    struct Target: Equatable {
        let sectionID: String
        let param: CatalogParam
        let knob: Int
    }

    private struct Overlay {
        struct Menu {
            var index = 0
            var picker: (options: [String], values: [String], index: Int, item: MenuItem)?
        }
        var menu: Menu?
        var modAssignHeld = false
        var blendOpen = false
        var blendFraction = 0.0
        var blendFlushPending = false
    }
    private var overlay = Overlay()
    var menuOpen: Bool { overlay.menu != nil }
    private var blendToken = 0

    private struct DeviceSession {
        var baseline: [Int: Double]?
        var baselineKey: String?
        var baselinePending: String?
        var snapshots: [[Int: Double]?] = [nil, nil]
        var nextStore = 0
        var lastRecalled: Int?
        var valueCache = [Int: Double]()
        var valuesReadAt = Date.distantPast
        var keyIDs = [String: [String: Int]]()
    }
    private var session = DeviceSession()
    private var sessionEpoch = 0
    static let blendInterval: TimeInterval = 0.06

    // Bank sent to Live
    private struct BankRequest: Equatable {
        var scope: String
        var indices: [Int?]
        var title: String
    }
    private var sentBank: BankRequest?
    private var sentBankKey = ""
    private var sentBankAt = Date.distantPast

    // Bulk read
    private var pendingRead: (token: Int, count: Int, completion: ([Int: Double]?) -> Void)?
    private var readQueue = [(([Int: Double]?) -> Void)]()

    init(backend: PigmentsEditorBackend? = nil) { self.backend = backend }

    // MARK: - Session

    func reset() {
        device = nil
        deviceKey = ""
        binding = nil
        bindings.removeAll()
        macroNamesByID.removeAll()
        sampleCache = nil
        lastRebuild = nil
        lastByTrack.removeAll()
        sectionID = nil
        navigationByDevice.removeAll()
        navigationKey = ""
        subpages.removeAll()
        clearEdits()
        session = DeviceSession()
        sessionEpoch += 1
        overlay = Overlay()
        blendToken += 1
        message = nil
        rebuildInFlight = false
        pendingRebuild = nil
        sentBank = nil
        pendingRead = nil
        readQueue.removeAll()
    }

    private func clearEdits() {
        edits = EditSession()
        routeCache = nil
        overlay.menu = nil
        pendingConfirm = nil
    }

    // MARK: - Activity

    /// The Device page is on a Pigments with a catalog: the editor replaces the normal knob page.
    var isActive: Bool { device?.scope == "device" && binding != nil }
    var modAssignActive: Bool { isActive && overlay.modAssignHeld }
    var hasDevice: Bool { device != nil }
    /// The MK3 built this Pigments, so snapshots and randomize work on a state it knows.
    var hasMK3State: Bool { binding?.hasState == true }
    var canRebuild: Bool { device?.nested == false }

    private var catalog: PigmentsCatalog? { backend?.catalog }

    private var canEditStructure: Bool {
        guard let binding, binding.hasState, canRebuild else { return false }
        return backend?.structuralEditsAllowed == true
    }

    /// The Pigments id the browser should replace on `track`: the focused one, or the last one seen there.
    func focusedID(onTrack track: String) -> String? {
        if let device, device.track == track, let id = device.id { return id }
        guard let last = lastByTrack[track] else { return nil }
        return last.id
    }

    func cacheMacroNames(_ names: [String], forID id: String) { macroNamesByID[id] = names }

    /// The factory preset index finished building: a Pigments that couldn't be resolved before gets its state now.
    func stateIndexBecameReady() {
        guard let binding, case .mapped(let reason) = binding.origin, reason == "Reading Pigments presets…" else { return }
        rebind()
        syncBank()
        onChange()
    }

    /// Macro names for the Pigments the knobs are on, from its state; nil when unknown.
    func macroNames() -> [String]? {
        if let binding, binding.origin == .state { return binding.macroNames }
        if let id = device?.id, let cached = macroNamesByID[id] { return cached }
        if let names = device?.names.prefix(4), names.count == 4 { return Array(names) }
        return nil
    }

    // MARK: - Live state

    func receive(device next: PigmentsDevice?, read: PigmentsReadResult? = nil, rebuild: PigmentsRebuildStatus? = nil) {
        var next = next
        if let layout = next?.layout, next?.names.isEmpty == true, let prior = lastByTrack[next?.track ?? ""], prior.layout == layout {
            next?.names = prior.names
        }
        let key = Self.key(of: next)
        device = next
        if let next {
            if !next.track.isEmpty { lastByTrack[next.track] = next }
            // The state is reported only on the Device and pad pages. Leaving them keeps the staged edits.
            if key != deviceKey {
                let place = Self.navigationKey(of: next)
                if place != navigationKey {
                    if !navigationKey.isEmpty {
                        if navigationByDevice.count >= 16, navigationByDevice[navigationKey] == nil { navigationByDevice.removeAll() }
                        navigationByDevice[navigationKey] = (sectionID, subpages)
                    }
                    let saved = navigationByDevice[place]
                    sectionID = saved?.section
                    subpages = saved?.subpages ?? [:]
                    navigationKey = place
                }
                deviceKey = key
                rebind()
            } else if next.scope == "device", session.baselineKey != deviceKey {
                // Bound on a pad page (no baseline there); the Device page needs one for ERASE + knob.
                requestBaseline()
            }
        }
        receiveRead(read)
        receiveRebuild(rebuild)
        syncBank()
    }

    /// The Device page as Live reports it. A bank Live dropped (the device changed under it) is sent again.
    func receive(page: ControlPage?) {
        guard let page, page.mode == "Device", device?.scope == "device", let sent = sentBank, sent.scope == "device",
              let banks = page.banks, !rebuildInFlight, binding != nil else { return }
        if banks != [String(sent.title.prefix(14))], now().timeIntervalSince(sentBankAt) > 1 {
            sentBank = nil
            syncBank()
        }
    }

    /// Reads and writes name the device they are meant for, so Live refuses them if another Pigments is in focus.
    private func targeted(_ fields: [String: Any]) -> [String: Any] {
        guard let id = device?.id else { return fields }
        var out = fields
        out["deviceId"] = id
        return out
    }

    private static func navigationKey(of device: PigmentsDevice) -> String {
        // An MK3-built Rack's chain is named after the state's id (`Pigments · <id>`), which every Apply changes.
        let chain = PigmentsID.parse(chainName: device.chain) == nil ? device.chain : PigmentsID.chainPrefix
        return [device.track, chain, String(device.position)].joined(separator: "\u{1}")
    }

    private static func key(of device: PigmentsDevice?) -> String {
        guard let device else { return "" }
        // The Rack's name is left out: renaming it (Save) is no reason to drop the editor's state.
        let layout = device.names.isEmpty ? "" : (device.layout ?? String(device.names.joined(separator: "|").hashValue))
        return [device.id ?? "-", device.chain, device.track, String(device.count), String(device.position), layout].joined(separator: "\u{1}")
    }

    private func rebind() {
        clearEdits()
        session = DeviceSession()
        sessionEpoch += 1
        overlay = Overlay()
        blendToken += 1
        if pendingRead != nil {
            pendingRead = nil
            readQueue.removeAll()
            if pendingRebuild == nil { rebuildInFlight = false }
        }
        guard let device, let catalog else {
            binding = nil
            return
        }
        let key = deviceKey
        if let cached = bindings[key] {
            binding = cached
        } else {
            let resolved = resolve(device: device, catalog: catalog)
            if bindings.count > 12 { bindings.removeAll() }
            // Not cached while the preset index is still building: `stateIndexBecameReady` resolves it again.
            if case .mapped(let reason) = resolved.origin, reason == "Reading Pigments presets…" {} else { bindings[key] = resolved }
            binding = resolved
        }
        if let id = binding?.id, let names = binding?.macroNames, binding?.origin == .state { macroNamesByID[id] = names }
        if let sectionID, binding?.window.section(sectionID) == nil { self.sectionID = nil }
        if self.sectionID == nil { self.sectionID = binding?.window.sections.first?.id }
        if device.scope == "device" { requestBaseline() }
    }

    // MARK: - Resolving the window

    /// Whether Live's device has the layout this window was written with. The count must match exactly; the names are
    /// a check that Live kept our parameter order, not an exact contract: the VST3 plug-in names some parameters
    /// differently from Pigments' resource files (`Env Amp Attack` for `Env VCA Attack`, `Aux Send Volume` for
    /// `Voice Send Level`, measured in Live 12.4 with Pigments 7.0.1). So nine in ten names must agree, Macros 1-4
    /// (renamed per preset) aside. A foreign layout (Live's default 128 or another configuration) agrees on far fewer.
    static func layoutMatches(_ window: PigmentsWindow, device: PigmentsDevice) -> Bool {
        layoutScore(window.params, device: device) != nil
    }

    private static func layoutScore(_ params: [CatalogParam], device: PigmentsDevice) -> Int? {
        guard device.count == params.count + 1, device.names.count == params.count else { return nil }
        var compared = 0, agreed = 0
        for (param, name) in zip(params, device.names) where !CatalogParam.isMacro(param.name) {
            compared += 1
            if String(param.name.prefix(32)) == name || Self.liveName(param.name) == name { agreed += 1 }
        }
        return agreed * 10 >= compared * 9 ? agreed : nil
    }

    /// Known differences between the catalog's names and the ones Pigments' VST3 reports in Live.
    static func liveName(_ catalogName: String) -> String {
        var name = catalogName
        if name.hasPrefix("Env VCA ") { name = "Env Amp " + name.dropFirst("Env VCA ".count) }
        let renamed = ["Voice Send Level": "Aux Send Volume", "Bus Send Volume": "Aux Return Volume",
                       "FX Bus Send Bypass": "Aux Bus Bypass"]
        if let other = renamed[name] { name = other }
        if name.hasSuffix(" Sync Source"), name.hasPrefix("Wavetable ") { name = String(name.dropLast(" Sync Source".count)) + " Retrig Source" }
        return String(name.prefix(32))
    }

    private func resolve(device: PigmentsDevice, catalog: PigmentsCatalog) -> Binding {
        var reason = "No saved state for this Pigments"
        if let id = device.id {
            reason = "Pigments state \(id) not found"
            if let data = backend?.store.load(id: id), let archive = try? PigmentsArchive(data: data) {
                let structure = PigmentsStructure(archive: archive, catalog: catalog)
                let saved = backend?.store.savedWindows(for: id)
                let matches = (saved?.windows ?? []).compactMap { record -> (params: [CatalogParam], boost: Set<String>, score: Int)? in
                    let params = record.params.compactMap(catalog.param(id:))
                    guard params.count == record.params.count, Set(record.params).count == params.count,
                          let score = Self.layoutScore(params, device: device) else { return nil }
                    return (params, record.boost, score)
                }
                var window: PigmentsWindow
                var boost = saved?.legacyBoost ?? []
                if let match = matches.max(by: { $0.score < $1.score }) {
                    boost = match.boost
                    window = WindowCompiler.restore(params: match.params, structure: structure, catalog: catalog)
                } else {
                    // Factory exports and older Racks can predate the saved parameter list.
                    window = WindowCompiler.compile(structure: structure, catalog: catalog, boost: boost)
                    if !boost.isEmpty && !Self.layoutMatches(window, device: device) {
                        boost = []
                        window = WindowCompiler.compile(structure: structure, catalog: catalog)
                    }
                }
                if Self.layoutMatches(window, device: device) {
                    return Binding(id: id, origin: .state, window: window, archive: archive, structure: structure, boost: boost,
                                   paramAtIndex: Self.paramsByIndex(window), macroNames: structure.macroNames)
                }
                reason = "Layout doesn't match this Pigments · default layout"
                Self.recordMismatch(id: id, window: window, device: device)
            } else if backend?.stateIndexReady == false {
                reason = "Reading Pigments presets…"
            }
        }
        let window = Self.remap(WindowCompiler.defaultWindow(catalog: catalog), names: device.names)
        let macros = device.names.count >= 4 ? Array(device.names.prefix(4)) : (1...4).map { "Macro \($0)" }
        return Binding(id: nil, origin: .mapped(reason: reason), window: window, archive: nil, structure: nil, boost: [],
                       paramAtIndex: Self.paramsByIndex(window), macroNames: macros)
    }

    /// Writes what Live reported next to what the window expected (`pigments-layout-mismatch.json`), to diagnose why a
    /// state the MK3 built didn't bind.
    static func recordMismatch(id: String, window: PigmentsWindow, device: PigmentsDevice) {
        let url = PigmentsLibrary.cacheURL.deletingLastPathComponent().appendingPathComponent("pigments-layout-mismatch.json")
        let report: [String: Any] = ["id": id, "liveCount": device.count, "windowCount": window.params.count,
                                     "liveNames": device.names, "windowNames": window.params.map(\.name),
                                     "windowKeys": window.params.map { $0.key ?? "" }]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted]) { try? data.write(to: url) }
    }

    private static func paramsByIndex(_ window: PigmentsWindow) -> [Int: CatalogParam] {
        var map = [Int: CatalogParam]()
        for section in window.sections {
            for page in section.subpages {
                for case let .live(index, param)? in page.slots { map[index] = param }
            }
        }
        for (i, p) in window.params.enumerated() where map[i + 1] == nil { map[i + 1] = p }
        return map
    }

    /// The default layout with indices taken from Live's parameter names. Repeated names (`Coarse` x2) are matched in
    /// order of appearance. Whatever Live doesn't have becomes a hidden slot.
    static func remap(_ window: PigmentsWindow, names: [String]) -> PigmentsWindow {
        var occurrences = [String: [Int]]()
        for (i, name) in names.enumerated() { occurrences[name, default: []].append(i + 1) }
        var used = [String: Int]()
        var out = window
        var live = [CatalogParam?](repeating: nil, count: names.count)
        out.sections = window.sections.map { section in
            var section = section
            section.subpages = section.subpages.map { page in
                var page = page
                page.slots = page.slots.map { slot in
                    guard let param = slot?.param else { return nil }
                    let plain = String(param.name.prefix(32))
                    let name = occurrences[plain] == nil ? liveName(param.name) : plain
                    let n = used[name] ?? 0
                    if let list = occurrences[name], n < list.count {
                        used[name] = n + 1
                        live[list[n] - 1] = param
                        return .live(index: list[n], param: param)
                    }
                    // Pigments renames Macros 1-4 per preset; they are its first four parameters.
                    if CatalogParam.isMacro(param.name), let k = Int(param.name.suffix(1)), names.count >= 4, live[k - 1] == nil,
                       occurrences[names[k - 1]]?.first == k, (used[names[k - 1]] ?? 0) == 0 {
                        used[names[k - 1]] = 1
                        live[k - 1] = param
                        return .live(index: k, param: param)
                    }
                    return .hidden(param: param)
                }
                return page
            }
            return section
        }
        out.params = live.compactMap { $0 }
        return out
    }

    // MARK: - Boost sidecar (sections the user asked to add to the window)

    // MARK: - Navigation

    var sections: [WindowSection] { binding?.window.sections ?? [] }

    var sectionIndex: Int {
        guard let sectionID, let i = sections.firstIndex(where: { $0.id == sectionID }) else { return 0 }
        return i
    }

    var currentSection: WindowSection? {
        let all = sections
        return all.indices.contains(sectionIndex) ? all[sectionIndex] : nil
    }

    var subpageIndex: Int {
        guard let section = currentSection else { return 0 }
        return min(subpages[section.id] ?? 0, max(0, section.subpages.count - 1))
    }

    var currentSubpage: WindowSubpage? {
        guard let section = currentSection, section.subpages.indices.contains(subpageIndex) else { return nil }
        return section.subpages[subpageIndex]
    }

    private func navigated() {
        overlay.menu = nil
        target = nil
        edits.activeRoute = nil
        overlay.blendOpen = false
        syncBank()
        refreshValuesIfNeeded()
    }

    /// ◀ ▶: the previous or next section.
    func stepSection(_ delta: Int) {
        let all = sections
        guard !all.isEmpty else { return }
        let next = max(0, min(all.count - 1, sectionIndex + delta))
        sectionID = all[next].id
        navigated()
    }

    /// SHIFT + ◀ ▶: the first section of the previous or next group.
    func stepGroup(_ delta: Int) {
        let all = sections
        guard let section = currentSection, !all.isEmpty else { return }
        let groups = Self.groupOrder.filter { group in all.contains { $0.group == group } }
        guard let at = groups.firstIndex(of: section.group) else { return }
        let to = at + delta
        guard groups.indices.contains(to), let first = all.first(where: { $0.group == groups[to] }) else { return }
        sectionID = first.id
        navigated()
    }

    /// D1-D7.
    func selectSubpage(_ index: Int) {
        guard let section = currentSection, section.subpages.indices.contains(index) else { return }
        subpages[section.id] = index
        navigated()
    }

    // MARK: - Bank

    private func slotIndices(_ page: WindowSubpage) -> [Int?] { page.slots.map { $0?.liveIndex } }

    private func desiredBank() -> BankRequest? {
        guard let device, let binding, !rebuildInFlight else { return nil }
        switch device.scope {
        case "device":
            guard let page = currentSubpage else { return nil }
            return BankRequest(scope: "device", indices: slotIndices(page), title: page.title)
        case "sound":
            guard device.id != nil, binding.origin == .state,
                  let page = binding.window.section("global")?.subpages.first else { return nil }
            return BankRequest(scope: "sound", indices: slotIndices(page), title: "Macros")
        default:
            return nil
        }
    }

    /// Tells Live which eight parameters the knobs drive whenever the section, sub-page or window changes, and gives the
    /// normal banks back when the editor is left.
    func syncBank() {
        let wanted = desiredBank()
        if let wanted {
            guard wanted != sentBank || deviceKey != sentBankKey else { return }
            var fields: [String: Any] = ["scope": wanted.scope, "indices": wanted.indices.map { $0.map { $0 as Any } ?? NSNull() },
                                         "title": wanted.title]
            if binding?.hasState == true, let layout = device?.layout { fields["knownLayout"] = layout }
            send("pigments.bank", fields)
            sentBank = wanted
            sentBankKey = deviceKey
            sentBankAt = now()
        } else if let sent = sentBank {
            if !rebuildInFlight { send("pigments.bank", ["scope": sent.scope, "indices": [Any]()]) }
            sentBank = nil
        }
    }

    // MARK: - Bulk reads

    func readAll(_ completion: @escaping ([Int: Double]?) -> Void) {
        guard device != nil else { completion(nil); return }
        if pendingRead != nil { readQueue.append(completion); return }
        let total = max(0, min(128, (device?.count ?? 1) - 1))
        guard total > 0 else { completion([:]); return }
        readToken += 1
        let token = readToken
        pendingRead = (token, total, completion)
        send("pigments.read", targeted(["token": token, "start": 1, "count": total]))
        schedule(4) { [weak self] in
            guard let self, self.pendingRead?.token == token else { return }
            self.finishRead(nil)
        }
    }

    private func finishRead(_ values: [Int: Double]?) {
        guard let job = pendingRead else { return }
        pendingRead = nil
        if let values { absorb(values, complete: true) }
        job.completion(values)
        if !readQueue.isEmpty {
            let next = readQueue.removeFirst()
            readAll(next)
        }
    }

    private func receiveRead(_ read: PigmentsReadResult?) {
        guard let read, let pendingRead, read.token == pendingRead.token, read.start == 1 else { return }
        guard read.values.count == pendingRead.count else { finishRead(nil); return }
        finishRead(Dictionary(uniqueKeysWithValues: read.values.enumerated().map { ($0 + 1, $1) }))
    }

    private func requestBaseline() {
        guard device?.scope == "device", binding != nil, session.baselinePending != deviceKey else { return }
        let key = deviceKey
        session.baselinePending = key
        readAll { [weak self] values in
            guard let self, self.deviceKey == key else { return }
            self.session.baselinePending = nil
            guard let values else { return }
            self.session.baseline = values
            self.session.baselineKey = key
        }
    }

    // MARK: - Slots, knobs

    func slot(at knob: Int) -> WindowSlot? {
        guard let page = currentSubpage, page.slots.indices.contains(knob) else { return nil }
        return page.slots[knob]
    }

    enum KnobTouch: Equatable {
        /// Start a normal gesture: Live's knob drives the bound parameter.
        case gesture
        /// The editor took the touch (empty or hidden slot, mod assign, reset).
        case handled
    }

    func knobTouched(_ knob: Int, erase: Bool) -> KnobTouch {
        guard isActive, let section = currentSection else { return .gesture }
        if overlay.blendOpen && knob == 7 && !overlay.modAssignHeld {
            scheduleBlendClose()
            return .handled
        }
        guard let slot = slot(at: knob) else {
            if overlay.modAssignHeld { target = nil }
            return .handled
        }
        target = Target(sectionID: section.id, param: slot.param, knob: knob)
        edits.amountRemainder = 0
        pickActiveRoute()
        switch slot {
        case .hidden:
            // While SAMPLING is held a touch only picks the mod target; it doesn't ask for the section.
            if overlay.modAssignHeld { return .handled }
            edits.hiddenWanted.insert(section.id)
            flash(hiddenHint, seconds: 3, warning: true)
            return .handled
        case .live(let index, let param):
            if overlay.modAssignHeld { return .handled }
            if erase {
                resetKnob(index: index, name: param.name)
                return .handled
            }
            return .gesture
        }
    }

    /// ERASE + knob touch: back to the value at load or the last rebuild.
    private func resetKnob(index: Int, name: String) {
        guard let value = session.baseline?[index] else {
            flash("Nothing to reset to yet")
            return
        }
        send("pigments.set", targeted(["values": [[index as Any, value as Any]]]))
        absorb([index: value], complete: false)
        flash("\(name) reset")
    }

    /// A knob turn the editor handles itself. False means Live's knob should move the parameter.
    func knobTurned(_ knob: Int, delta: Int, span: Int, fine: Bool) -> Bool {
        guard isActive else { return false }
        if overlay.blendOpen && knob == 7 {
            turnBlend(delta: delta, span: span)
            return true
        }
        guard let section = currentSection else { return false }
        let slot = slot(at: knob)
        if overlay.modAssignHeld {
            if let slot, target?.knob != knob || target?.param != slot.param {
                target = Target(sectionID: section.id, param: slot.param, knob: knob)
                pickActiveRoute()
            }
            guard slot != nil else { return true }
            edits.amountRemainder += Double(delta) * 127 / Double(max(1, span))
            let steps = Int(edits.amountRemainder)
            if steps != 0 {
                edits.amountRemainder -= Double(steps)
                nudgeAmount(steps: steps, fine: fine)
            }
            return true
        }
        switch slot {
        case .none:
            return true
        case .hidden?:
            edits.hiddenWanted.insert(section.id)
            flash(hiddenHint, seconds: 3, warning: true)
            return true
        case .live?:
            return false
        }
    }

    // MARK: - Mod assign

    func setModAssign(_ down: Bool) {
        guard overlay.modAssignHeld != down else { return }
        overlay.modAssignHeld = down && isActive
        edits.amountRemainder = 0
        if overlay.modAssignHeld { closeMenu() }
        onChange()
    }

    private func destinationTokens(_ param: CatalogParam) -> [String] {
        catalog?.destinationsByParamId[param.id] ?? []
    }

    /// The sources on the 16 pads of a page, pad 1 first. Nil where the catalog doesn't know the token.
    func sources(page: Int) -> [PigmentsCatalog.ModSource?] {
        let tokens = Self.sourcePages.indices.contains(page) ? Self.sourcePages[page] : []
        return (0..<16).map { i in
            guard tokens.indices.contains(i) else { return nil }
            return catalog?.sourceByToken[tokens[i]]
        }
    }

    struct EffectiveRoute: Equatable {
        let id: PigmentsRouteID
        let amount: Double
        let staged: Bool
    }

    /// The routes the window shows: the state's, minus staged removals, with staged amounts and additions.
    private var routeCache: [EffectiveRoute]?
    func effectiveRoutes() -> [EffectiveRoute] {
        if let routeCache { return routeCache }
        var routes = [EffectiveRoute]()
        for route in binding?.structure?.routes ?? [] {
            let id = PigmentsRouteID(destination: route.destination, source: route.source)
            if staged.routeRemovals.contains(id) { continue }
            if let edited = staged.routeEdits[id] {
                routes.append(EffectiveRoute(id: id, amount: edited, staged: true))
            } else {
                routes.append(EffectiveRoute(id: id, amount: route.amount, staged: false))
            }
        }
        for (id, amount) in staged.routeAdds.sorted(by: { ($0.key.destination, $0.key.source) < ($1.key.destination, $1.key.source) })
        where !routes.contains(where: { $0.id == id }) {
            routes.append(EffectiveRoute(id: id, amount: amount, staged: true))
        }
        routeCache = routes
        return routes
    }

    private func routes(to param: CatalogParam) -> [EffectiveRoute] {
        let tokens = Set(destinationTokens(param))
        return effectiveRoutes().filter { tokens.contains($0.id.destination) }
    }

    private func pickActiveRoute() {
        guard let param = target?.param else { edits.activeRoute = nil; return }
        let list = routes(to: param)
        if let current = edits.activeRoute, list.contains(where: { $0.id == current }) { return }
        edits.activeRoute = list.last?.id
    }

    static func amountText(_ norm: Double) -> String {
        let percent = Int(((norm - 0.5) * 200).rounded())
        return String(format: "%+d%%", percent)
    }

    /// A pad tap (or ERASE + tap) while SAMPLING is held. `printed` is the pad's printed number minus one.
    @discardableResult
    func modPad(printed: Int, erase: Bool, page: Int) -> Bool {
        guard modAssignActive else { return false }
        let list = sources(page: page)
        guard list.indices.contains(printed), let source = list[printed] else { return true }
        guard let target else {
            flash("Touch a knob first, then tap a source")
            return true
        }
        guard canEditStructure else {
            flash(structureBlocker() ?? "Mod routes can't be edited here", warning: true)
            return true
        }
        let tokens = destinationTokens(target.param)
        guard let token = tokens.first else {
            flash("\(target.param.name) can't be modulated")
            return true
        }
        // A preset's route may use an older token for the same parameter (`WT1 Coarse` for `Engine1 Coarse`): edit that one.
        let existing = routes(to: target.param).first { $0.id.source == source.token }
        let removed = staged.routeRemovals.sorted { $0.destination < $1.destination }
            .first { $0.source == source.token && tokens.contains($0.destination) }
        let id = existing?.id ?? removed ?? PigmentsRouteID(destination: token, source: source.token)
        if erase {
            if staged.routeAdds.removeValue(forKey: id) != nil {
                staged.routeEdits.removeValue(forKey: id)
                if edits.activeRoute == id { pickActiveRoute() }
                flash("\(source.label) route dropped")
            } else if existing != nil {
                staged.routeEdits.removeValue(forKey: id)
                staged.routeRemovals.insert(id)
                if edits.activeRoute == id { edits.activeRoute = nil; pickActiveRoute() }
                flash("\(source.label) → \(target.param.name) will be removed")
            } else {
                flash("No \(source.label) route here")
            }
            return true
        }
        if existing == nil {
            staged.routeRemovals.remove(id)
            if let kept = binding?.structure?.routes.first(where: { $0.destination == id.destination && $0.source == id.source }) {
                // Taking back a staged removal: the route keeps its amount.
                flash("\(source.label) → \(target.param.name) \(Self.amountText(staged.routeEdits[id] ?? kept.amount)) · kept")
            } else {
                staged.routeAdds[id] = 0.5 + Self.defaultRouteDepth / 2
                flash("\(source.label) → \(target.param.name) \(Self.amountText(0.5 + Self.defaultRouteDepth / 2)) · turn the knob to set")
            }
        } else if let existing {
            flash("\(source.label) → \(target.param.name) \(Self.amountText(existing.amount))")
        }
        edits.activeRoute = id
        return true
    }

    private func nudgeAmount(steps: Int, fine: Bool) {
        guard let target else { return }
        guard canEditStructure else {
            flash(structureBlocker() ?? "Mod routes can't be edited here", warning: true)
            return
        }
        guard let id = edits.activeRoute, let route = routes(to: target.param).first(where: { $0.id == id }) else {
            flash("Tap a source pad first")
            return
        }
        let depth = max(-1, min(1, (route.amount - 0.5) * 2 + Double(steps) * (fine ? 0.0025 : 0.01)))
        let norm = 0.5 + depth / 2
        if staged.routeAdds[id] != nil {
            staged.routeAdds[id] = norm
        } else {
            staged.routeEdits[id] = norm
        }
        flash("\(id.source) → \(target.param.name) \(Self.amountText(norm))", seconds: 1.5)
    }

    // MARK: - D8, menu, staging

    private func structureBlocker() -> String? {
        guard let device, let binding else { return "No Pigments here" }
        if device.nested { return "Inside your own Rack · can't be rebuilt" }
        if !binding.hasState { return "No saved state · D8 Make editable" }
        if backend?.structuralEditsAllowed != true {
            let installed = backend?.installedVersion ?? "unknown"
            return "Structure editing is off · Pigments \(installed) ≠ catalog \(catalog?.pigmentsVersion ?? "?")"
        }
        return nil
    }

    func d8(shift: Bool) {
        guard isActive else { return }
        if shift {
            discard()
            return
        }
        if rebuildInFlight {
            flash("Applying…")
            return
        }
        if menuOpen {
            menuBack()
            return
        }
        guard let binding, let device else { return }
        // The second press after the automation warning confirms what the first one started.
        if let pendingConfirm, case let .rebuild(kind) = pendingConfirm.action, pendingConfirm.until > now() {
            rebuild(kind: kind)
            return
        }
        if !binding.hasState && staged.isEmpty {
            makeEditable(device: device)
            return
        }
        // A section with structure choices always opens its menu, so more changes can be staged anywhere.
        // The menu then leads with "Apply" / "Add to window", and the cursor starts there.
        if d8OpensMenu {
            openMenu()
            return
        }
        if !staged.isEmpty {
            rebuild(kind: .apply)
            return
        }
        if let id = currentSection?.id, edits.hiddenWanted.contains(id) {
            rebuild(kind: .boost)
            return
        }
        if let blocker = structureBlocker() {
            flash(blocker, warning: true)
            return
        }
        openMenu()
    }

    /// D8 on a Pigments the MK3 didn't build: rebuilding replaces its sound with the matching preset (or Init) plus the
    /// values Live reports, so the first press says which and a second press within 8 s confirms.
    private func makeEditable(device: PigmentsDevice) {
        if device.nested {
            flash("Inside your own Rack · can't be rebuilt", warning: true)
            return
        }
        if backend?.structuralEditsAllowed != true {
            flash(structureBlocker() ?? "Structure editing is off", warning: true)
            return
        }
        if confirmed(.makeEditable) {
            pendingConfirm = nil
            rebuild(kind: .makeEditable)
            return
        }
        pendingConfirm = PendingConfirm(action: .makeEditable, until: now().addingTimeInterval(8))
        let base = backend?.preset(matchingRackName: device.rack).map { "preset \($0.name)" } ?? "Init (no matching preset)"
        flash("Rebuilds from \(base) · edits made in Pigments' window are lost · D8 again", seconds: 8, warning: true)
    }

    func discard() {
        guard !staged.isEmpty else {
            if !edits.hiddenWanted.isEmpty {
                edits.hiddenWanted.removeAll()
                flash("Won't add hidden controls")
                return
            }
            flash("Nothing to discard")
            return
        }
        let count = staged.count
        edits.hiddenWanted.removeAll()
        staged = PigmentsStagedEdits()
        edits.activeRoute = nil
        overlay.menu?.picker = nil
        pickActiveRoute()
        flash("Discarded \(count) change\(count == 1 ? "" : "s")")
    }

    // Menu

    enum MenuAction: Equatable {
        case type(kind: PigmentsTypeKind, key: String, slot: Int)
        case wavetable(engine: Int)
        case sample(engine: Int)
        /// The files of one sample folder (the second level of the sample picker).
        case sampleIn(engine: Int, folder: String)
        case bypass(key: String)
        /// An on/off switch (1 = on), unlike `bypass` (1 = off).
        case toggle(key: String)
        /// Analog oscillator `osc` of engine `engine`.
        case wave(engine: Int, osc: Int)
        case route(PigmentsRouteID)
        case apply
        case addToWindow
    }

    struct MenuItem: Equatable {
        var title: String
        var action: MenuAction
    }

    private func typeNames(_ kind: PigmentsTypeKind) -> [String] {
        guard let enums = catalog?.enums else { return [] }
        let list: [PigmentsCatalog.EnumValue]
        switch kind {
        case .engine: list = enums.engineTypes
        case .filter: list = enums.filterTypes
        case .fx: list = enums.fxTypes
        case .random: list = enums.randomTypes ?? []
        }
        return list.sorted { $0.value < $1.value }.map(\.name)
    }

    /// The menu: commit actions first (when there is something to commit), then the section's own choices.
    private func menuItems() -> [MenuItem] {
        var items = [MenuItem]()
        if !staged.isEmpty {
            items.append(MenuItem(title: "Apply \(staged.count) change\(staged.count == 1 ? "" : "s")", action: .apply))
        }
        if let section = currentSection, edits.hiddenWanted.contains(section.id), staged.isEmpty {
            items.append(MenuItem(title: "Add \(section.title) to window", action: .addToWindow))
        }
        return items + sectionMenuItems()
    }

    private func sectionMenuItems() -> [MenuItem] {
        guard let section = currentSection, let structure = binding?.structure else { return [] }
        var items = [MenuItem]()
        let id = section.id
        if id == "engine1" || id == "engine2" {
            let n = id == "engine1" ? 1 : 2
            items.append(MenuItem(title: "Engine type", action: .type(kind: .engine, key: "Engine\(n)_ModuleType", slot: n)))
            let type = staged.types["Engine\(n)_ModuleType"] ?? structure.engineType(n)
            if type == "Wavetable" { items.append(MenuItem(title: "Wavetable", action: .wavetable(engine: n))) }
            if type == "Sample" { items.append(MenuItem(title: "Sample", action: .sample(engine: n))) }
            items.append(MenuItem(title: "Engine \(n)", action: .bypass(key: "Engine\(n)_Bypass")))
            if type == "Analog" {
                // Pigments doesn't publish these as parameters: they change with Apply.
                for osc in 1...3 { items.append(MenuItem(title: "Osc \(osc) wave", action: .wave(engine: n, osc: osc))) }
                items.append(MenuItem(title: "Osc 2 sync to Osc 1", action: .toggle(key: "Engine\(n)_VA3Osc_HardSync")))
            }
        } else if id == "filter1" || id == "filter2" {
            let n = id == "filter1" ? 1 : 2
            items.append(MenuItem(title: "Filter type", action: .type(kind: .filter, key: "Filter\(n)_ModuleType", slot: n)))
            items.append(MenuItem(title: "Filter \(n)", action: .bypass(key: "Filter\(n)_Bypass")))
        } else if let k = WindowCompiler.fxSections.firstIndex(of: id) {
            items.append(MenuItem(title: "FX type", action: .type(kind: .fx, key: "FX\(k + 1)_ModuleType", slot: k + 1)))
            items.append(MenuItem(title: "FX slot", action: .bypass(key: "FX\(k + 1)_Bypass")))
        } else if id.hasPrefix("rand"), let n = Int(id.suffix(1)), (1...3).contains(n) {
            items.append(MenuItem(title: "Random type", action: .type(kind: .random, key: "Random\(n)_ModuleType", slot: n)))
        } else if id == "utility" {
            items.append(MenuItem(title: "Utility", action: .bypass(key: "Utility_GlobalOnOff")))
            items.append(MenuItem(title: "Sub Osc", action: .bypass(key: "Utility_Osc_OnOff")))
            items.append(MenuItem(title: "Noise 1", action: .bypass(key: "Utility_Noise1_OnOff")))
            items.append(MenuItem(title: "Noise 2", action: .bypass(key: "Utility_Noise2_OnOff")))
        }
        let ids = Set(section.subpages.flatMap { $0.slots.compactMap { $0?.param.id } })
        let tokens = Set(ids.flatMap { catalog?.destinationsByParamId[$0] ?? [] })
        for route in effectiveRoutes() where tokens.contains(route.id.destination) {
            items.append(MenuItem(title: "\(sourceLabel( route.id.source)) → \(route.id.destination)", action: .route(route.id)))
        }
        for id in staged.routeRemovals.sorted(by: { ($0.destination, $0.source) < ($1.destination, $1.source) }) where tokens.contains(id.destination) {
            items.append(MenuItem(title: "\(sourceLabel( id.source)) → \(id.destination)", action: .route(id)))
        }
        return items
    }

    private func sourceLabel(_ token: String) -> String {
        catalog?.sourceByToken[token]?.label ?? token
    }

    private func isBypassed(_ key: String) -> Bool {
        if let staged = staged.bypass[key] { return staged }
        return archiveBypassed(key)
    }

    /// The state's bypass switch. A missing Utility source key means bypassed (Pigments' default), any other means running.
    private func archiveBypassed(_ key: String) -> Bool {
        let fallback: Double = ["Utility_Osc_OnOff", "Utility_Noise1_OnOff", "Utility_Noise2_OnOff"].contains(key) ? 1 : 0
        return (binding?.archive?.double(key) ?? fallback) >= 0.5
    }

    private func currentType(for action: MenuAction) -> String? {
        guard case let .type(kind, key, slot) = action, let structure = binding?.structure else { return nil }
        if let staged = staged.types[key] { return staged }
        return structure.type(kind, slot: slot)
    }

    private func currentWavetable(_ engine: Int) -> String {
        staged.wavetables[engine] ?? binding?.archive?.value("Engine\(engine)_WavetablePresetName") ?? ""
    }

    /// Oscillator `osc`'s wave: staged, else the state's.
    private func currentWave(engine: Int, osc: Int) -> String? {
        if let staged = staged.waves[PigmentsAnalogWave.key(engine: engine, osc: osc)] { return staged }
        guard let archive = binding?.archive else { return nil }
        return PigmentsAnalogWave.name(in: archive, engine: engine, osc: osc, catalog: catalog)
    }

    /// The sample slot 1 of engine `engine` plays: staged, else the state's (the newer per-slot object first).
    private func currentSample(_ engine: Int) -> String? {
        if let path = staged.samples[engine] { return path }
        return binding?.archive?.samplePath(engine: engine)
    }

    /// Menu labels for sample paths: the file name, with its folder when two files share a name.
    static func sampleLabels(_ paths: [String]) -> [String] {
        let stems = paths.map { (($0 as NSString).lastPathComponent as NSString).deletingPathExtension }
        var seen = [String: Int]()
        for stem in stems { seen[stem, default: 0] += 1 }
        return zip(paths, stems).map { path, stem in
            guard seen[stem, default: 0] > 1 else { return stem }
            let folder = ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent
            return "\(stem) · \(folder)"
        }
    }

    private var sampleCache: (paths: [String], labels: [String])?

    /// The sample paths and their menu labels, computed once per list (it holds over a thousand files).
    private func sampleList() -> (paths: [String], labels: [String]) {
        if let sampleCache { return sampleCache }
        let paths = backend?.samplePaths() ?? []
        let list = (paths, Self.sampleLabels(paths))
        sampleCache = list
        return list
    }

    private func sampleLabel(_ path: String?) -> String {
        guard let path else { return "None" }
        let list = sampleList()
        if let i = list.paths.firstIndex(of: path) { return list.labels[i] }
        return ((path as NSString).lastPathComponent as NSString).deletingPathExtension
    }

    private func detail(for item: MenuItem) -> (text: String, staged: Bool) {
        switch item.action {
        case .type(_, let key, _): return (currentType(for: item.action) ?? "None", staged.types[key] != nil)
        case .wavetable(let engine): return (currentWavetable(engine).isEmpty ? "None" : currentWavetable(engine), staged.wavetables[engine] != nil)
        case .bypass(let key): return (isBypassed(key) ? "Off" : "On", staged.bypass[key] != nil)
        case .toggle(let key): return (isBypassed(key) ? "On" : "Off", staged.bypass[key] != nil)
        case .wave(let engine, let osc):
            return (currentWave(engine: engine, osc: osc) ?? "?", staged.waves[PigmentsAnalogWave.key(engine: engine, osc: osc)] != nil)
        case .sample(let engine): return (sampleLabel(currentSample(engine)), staged.samples[engine] != nil)
        case .sampleIn: return ("", false)
        case .apply, .addToWindow: return ("push", false)
        case .route(let id):
            if staged.routeRemovals.contains(id) { return ("remove", true) }
            let amount = effectiveRoutes().first { $0.id == id }?.amount ?? 0.5
            return (Self.amountText(amount), staged.routeEdits[id] != nil || staged.routeAdds[id] != nil)
        }
    }

    private func openMenu() {
        let items = menuItems()
        guard !items.isEmpty else {
            flash("Nothing structural here · SAMPLING + a knob adds a mod route")
            return
        }
        overlay.menu = Overlay.Menu()
    }

    func closeMenu() {
        overlay.menu = nil
    }

    /// 4-D tilt left (or D8) while the menu is open: from a sample folder back to the folders, else leave the list, else the menu.
    func menuBack() {
        if let picked = overlay.menu?.picker, case let .sampleIn(engine, folder) = picked.item.action {
            let folders = sampleFolders()
            overlay.menu?.picker = (folders.map { "\(Self.folderTitle($0.name)) · \($0.count)" }, folders.map(\.name),
                           folders.firstIndex { $0.name == folder } ?? 0, MenuItem(title: "Sample", action: .sample(engine: engine)))
        } else if overlay.menu?.picker != nil {
            overlay.menu?.picker = nil
        } else {
            closeMenu()
        }
    }

    private func openSampleFolder(_ folder: String, engine: Int) {
        let list = sampleList()
        let at = list.paths.indices.filter { Self.sampleFolder(list.paths[$0]) == folder }
        guard !at.isEmpty else { return }
        let paths = at.map { list.paths[$0] }
        overlay.menu?.picker = (at.map { list.labels[$0] }, paths, paths.firstIndex(of: currentSample(engine) ?? "") ?? 0,
                       MenuItem(title: Self.folderTitle(folder), action: .sampleIn(engine: engine, folder: folder)))
    }

    /// `Factory/Classic Samples/…` -> `Classic Samples`; `Misc/…` -> `Misc`.
    static func sampleFolder(_ path: String) -> String {
        let parts = path.split(separator: "/")
        return parts.first == "Factory" && parts.count > 2 ? String(parts[1]) : String(parts.first ?? "")
    }

    /// Pigments hides its engine-internal folders behind `__` (`__Noises`): shown without it.
    static func folderTitle(_ folder: String) -> String {
        folder.hasPrefix("__") ? String(folder.dropFirst(2)) : folder
    }

    /// Sample folders with their file counts; Pigments' internal `__` folders last.
    private func sampleFolders() -> [(name: String, count: Int)] {
        var counts = [String: Int]()
        for path in sampleList().paths { counts[Self.sampleFolder(path), default: 0] += 1 }
        return counts.map { ($0.key, $0.value) }.sorted { a, b in
            let ai = a.name.hasPrefix("__"), bi = b.name.hasPrefix("__")
            if ai != bi { return !ai }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    /// 4-D push with the menu closed: the Structure menu where the section has one (as D8).
    func encoderPush() {
        guard isActive, !rebuildInFlight else { return }
        if d8OpensMenu { openMenu() } else { flash("Nothing to choose here · ◀ ▶ changes section") }
    }

    /// 4-D encoder turn (or up/down) while the menu is open: choose.
    func menuMove(_ delta: Int) {
        guard menuOpen else { return }
        if var picked = overlay.menu?.picker {
            picked.index = max(0, min(picked.options.count - 1, picked.index + delta))
            overlay.menu?.picker = picked
        } else {
            let index = max(0, min(menuItems().count - 1, (overlay.menu?.index ?? 0) + delta))
            overlay.menu?.index = index
        }
    }

    /// 4-D push while the menu is open: open a list, or stage the choice.
    func menuPush() {
        guard menuOpen else { return }
        let items = menuItems()
        if let picked = overlay.menu?.picker, case .sample(let engine) = picked.item.action {
            openSampleFolder(picked.values[picked.index], engine: engine)
            return
        }
        if let picked = overlay.menu?.picker {
            // A choice this preset can't take keeps the list open, so another can be picked.
            if stage(item: picked.item, choice: picked.values[picked.index], index: picked.index) { overlay.menu?.picker = nil }
            return
        }
        guard let index = overlay.menu?.index, items.indices.contains(index) else { return }
        let item = items[index]
        switch item.action {
        case .type(let kind, _, _):
            let current = currentType(for: item.action)
            // Deprecated FX stay out of the list unless the slot already holds one.
            let names = typeNames(kind).filter { !$0.hasSuffix(" Deprecated") || $0 == current }
            guard !names.isEmpty, let catalog, let structure = binding?.structure else { return }
            // Types added after the preset's Pigments version can't be stored in it: say so in the list.
            let labels = names.map { name in
                structure.archiveValue(forType: name, kind: kind, catalog: catalog) == nil ? "\(name) · newer presets only" : name
            }
            overlay.menu?.picker = (labels, names, names.firstIndex { $0 == current } ?? 0, item)
        case .wave(let engine, let osc):
            let version = binding?.archive?.versionNumbers
            let names = PigmentsAnalogWave.names(version: nil, catalog: catalog)
            let labels = names.map { PigmentsAnalogWave.value(for: $0, version: version, catalog: catalog) == nil ? "\($0) · newer presets only" : $0 }
            overlay.menu?.picker = (labels, names, names.firstIndex(of: currentWave(engine: engine, osc: osc) ?? "") ?? 0, item)
        case .wavetable(let engine):
            let options = backend?.wavetableNames() ?? []
            guard !options.isEmpty else {
                flash("No wavetables found")
                return
            }
            overlay.menu?.picker = (options, options, options.firstIndex(of: currentWavetable(engine)) ?? 0, item)
        case .sample(let engine):
            // Over a thousand files: choose a folder first, then the file.
            let folders = sampleFolders()
            guard !folders.isEmpty else {
                flash("No Pigments samples found")
                return
            }
            let current = currentSample(engine).map(Self.sampleFolder)
            overlay.menu?.picker = (folders.map { "\(Self.folderTitle($0.name)) · \($0.count)" }, folders.map(\.name),
                           folders.firstIndex { $0.name == current } ?? 0, item)
        case .sampleIn:
            break
        case .bypass, .toggle, .route:
            stage(item: item, choice: nil, index: nil)
        case .apply:
            closeMenu()
            rebuild(kind: .apply)
        case .addToWindow:
            closeMenu()
            rebuild(kind: .boost)
        }
    }

    /// Stages a menu choice; false when the choice was refused. The cursor stays on the item, wherever it moved.
    @discardableResult
    private func stage(item: MenuItem, choice: String?, index: Int?) -> Bool {
        guard canEditStructure, let structure = binding?.structure, let catalog else {
            flash(structureBlocker() ?? "Can't stage here", warning: true)
            return false
        }
        switch item.action {
        case .type(let kind, let key, let slot):
            guard let choice else { return true }
            guard structure.archiveValue(forType: choice, kind: kind, catalog: catalog) != nil else {
                flash("\(choice) needs a newer Pigments preset", warning: true)
                return false
            }
            if currentType(for: item.action) == choice && staged.types[key] == nil { return true }
            let original = baseType(item.action)
            if original == choice { staged.types.removeValue(forKey: key) } else { staged.types[key] = choice }
            if kind == .engine {
                // A wavetable, sample or Analog wave staged for the engine's old type means nothing for the new one.
                if choice != "Wavetable" { staged.wavetables.removeValue(forKey: slot) }
                if choice != "Sample" { staged.samples.removeValue(forKey: slot) }
                if choice != "Analog" {
                    for osc in 1...3 { staged.waves.removeValue(forKey: PigmentsAnalogWave.key(engine: slot, osc: osc)) }
                    staged.bypass.removeValue(forKey: "Engine\(slot)_VA3Osc_HardSync")
                }
            }
        case .wavetable(let engine):
            guard let choice else { return true }
            let original = binding?.archive?.value("Engine\(engine)_WavetablePresetName") ?? ""
            if original == choice { staged.wavetables.removeValue(forKey: engine) } else { staged.wavetables[engine] = choice }
        case .sample:
            return true
        case .sampleIn(let engine, _):
            guard let path = choice, sampleList().paths.contains(path) else { return true }
            if binding?.archive?.samplePath(engine: engine) == path { staged.samples.removeValue(forKey: engine) } else { staged.samples[engine] = path }
        case .wave(let engine, let osc):
            guard let choice else { return true }
            guard PigmentsAnalogWave.value(for: choice, version: binding?.archive?.versionNumbers, catalog: catalog) != nil else {
                flash("\(choice) needs a newer Pigments preset", warning: true)
                return false
            }
            let key = PigmentsAnalogWave.key(engine: engine, osc: osc)
            let original = binding?.archive.flatMap { PigmentsAnalogWave.name(in: $0, engine: engine, osc: osc, catalog: catalog) }
            if original == choice { staged.waves.removeValue(forKey: key) } else { staged.waves[key] = choice }
        case .bypass(let key), .toggle(let key):
            let original = archiveBypassed(key)
            let next = !isBypassed(key)
            if next == original { staged.bypass.removeValue(forKey: key) } else { staged.bypass[key] = next }
        case .route(let id):
            if staged.routeRemovals.contains(id) {
                staged.routeRemovals.remove(id)
            } else if staged.routeAdds.removeValue(forKey: id) == nil {
                staged.routeEdits.removeValue(forKey: id)
                staged.routeRemovals.insert(id)
            }
        case .apply, .addToWindow:
            return true
        }
        // Staging the first change adds "Apply" on top, and a removed route moves down: follow the item.
        let items = menuItems()
        let index = items.firstIndex { $0.action == item.action } ?? overlay.menu?.index ?? 0
        overlay.menu?.index = max(0, min(index, items.count - 1))
        return true
    }

    private func baseType(_ action: MenuAction) -> String? {
        guard case let .type(kind, _, slot) = action, let structure = binding?.structure else { return nil }
        return structure.type(kind, slot: slot)
    }

    // MARK: - Rebuild

    enum RebuildKind { case apply, makeEditable, boost }

    private func rebuild(kind: RebuildKind) {
        guard let device, let backend, let binding else { return }
        guard device.nested == false else {
            flash("Inside your own Rack · can't be rebuilt", warning: true)
            return
        }
        guard !rebuildInFlight else {
            flash("Applying…")
            return
        }
        if device.automated, !confirmed(.rebuild(kind)) {
            pendingConfirm = PendingConfirm(action: .rebuild(kind), until: now().addingTimeInterval(8))
            flash("Live automation on Pigments will be lost · D8 again to apply", seconds: 8, warning: true)
            return
        }
        pendingConfirm = nil
        var boost = binding.boost
        if kind == .boost || kind == .apply { boost.formUnion(edits.hiddenWanted) }
        let key = deviceKey
        rebuildInFlight = true
        flash("Reading values…", seconds: 10)
        readAll { [weak self] values in
            guard let self else { return }
            guard self.deviceKey == key else {
                self.rebuildInFlight = false
                self.syncBank()
                self.onChange()
                return
            }
            guard let values else {
                self.rebuildInFlight = false
                self.flash("Couldn't read the device · try again", warning: true)
                self.onChange()
                return
            }
            self.compileAndSend(kind: kind, values: values, boost: boost, backend: backend, binding: binding, device: device)
        }
    }

    /// The archive a rebuild starts from: the device's own state, or the matching preset / Init for a device the MK3 didn't build.
    private func baseArchive(kind: RebuildKind, backend: PigmentsEditorBackend, binding: Binding, device: PigmentsDevice) -> (PigmentsArchive, String)? {
        if binding.hasState, let archive = binding.archive { return (archive, device.rack) }
        if let preset = backend.preset(matchingRackName: device.rack), let data = try? backend.archive(for: preset),
           let archive = try? PigmentsArchive(data: data) {
            return (archive, preset.name)
        }
        guard let data = backend.initArchive(engineType: "Wavetable"), let archive = try? PigmentsArchive(data: data) else { return nil }
        return (archive, "Init")
    }

    func updatedArchive(from base: PigmentsArchive, values: [Int: Double], binding: Binding, includeStaged: Bool) -> PigmentsArchive? {
        guard let catalog else { return nil }
        let edits = includeStaged ? staged : PigmentsStagedEdits()
        return edits.updatedArchive(from: base, values: values, paramAtIndex: binding.paramAtIndex, catalog: catalog)
    }

    private func compileAndSend(kind: RebuildKind, values: [Int: Double], boost: Set<String>, backend: PigmentsEditorBackend,
                                binding: Binding, device: PigmentsDevice) {
        guard let (base, baseName) = baseArchive(kind: kind, backend: backend, binding: binding, device: device) else {
            rebuildInFlight = false
            flash("No preset or Init template to rebuild from", warning: true)
            onChange()
            return
        }
        guard let archive = updatedArchive(from: base, values: values, binding: binding, includeStaged: kind == .apply) else {
            rebuildInFlight = false
            flash("Couldn't apply the staged edits", warning: true)
            onChange()
            return
        }
        let data = archive.serialized()
        let replaceID = device.id
        // A bare Pigments has no Rack name: the new Rack is named after the preset it was rebuilt from.
        let rackName = !device.rack.isEmpty ? device.rack : baseName.isEmpty || baseName == "Init" ? "Pigments" : baseName
        flash("Applying… Edits made in Pigments' window aren't kept", seconds: 30)
        let key = deviceKey
        backend.writeScratch(archive: data, libraryRoot: libraryRoot, boost: boost) { [weak self] result in
            guard let self else { return }
            // A reset, a disconnect or another Pigments in focus while the file was written: send nothing.
            guard self.rebuildInFlight, self.deviceKey == key else {
                if self.deviceKey != key { self.rebuildInFlight = false; self.syncBank(); self.onChange() }
                return
            }
            switch result {
            case .failure(let error):
                self.rebuildInFlight = false
                self.flash("Couldn't build the preset: \(error)", warning: true)
                self.onChange()
            case .success(let built):
                self.rebuildToken += 1
                let token = self.rebuildToken
                let fields: [String: Any] = ["token": token, "parts": built.parts, "rackName": rackName,
                                             "replaceId": replaceID.map { $0 as Any } ?? NSNull()]
                self.pendingRebuild = fields
                self.rebuildAttempts = 0
                self.send("pigments.rebuild", fields)
                self.schedule(40) { [weak self] in
                    guard let self, self.rebuildInFlight, self.rebuildToken == token else { return }
                    self.rebuildInFlight = false
                    self.flash("The rebuild didn't finish · check Live", warning: true)
                    self.onChange()
                }
                self.onChange()
            }
        }
    }

    func commandResult(_ result: CommandResult) {
        switch result.action {
        case "pigments.rebuild":
            guard rebuildInFlight else { return }
            if result.ok { return }
            if result.retry, rebuildAttempts < 8, let fields = pendingRebuild {
                rebuildAttempts += 1
                let token = rebuildToken
                schedule(0.4) { [weak self] in
                    guard let self, self.rebuildInFlight, self.rebuildToken == token else { return }
                    self.send("pigments.rebuild", fields)
                }
                return
            }
            rebuildInFlight = false
            flash(result.message.flatMap { $0.isEmpty ? nil : $0 } ?? "Couldn't rebuild the Pigments", warning: true)
            onChange()
        case "pigments.read":
            if !result.ok, let pendingRead, result.fields["token"] as? Int == pendingRead.token { finishRead(nil) }
        case "pigments.set", "pigments.bank":
            if !result.ok, let text = result.message, !text.isEmpty { flash(text, warning: true) }
        default:
            break
        }
    }

    private func receiveRebuild(_ status: PigmentsRebuildStatus?) {
        guard let status, status.token != lastRebuild || status.status == "pending" else { return }
        guard rebuildInFlight, status.token == rebuildToken else { return }
        switch status.status {
        case "done":
            lastRebuild = status.token
            rebuildInFlight = false
            clearEdits()
            flash(status.message.isEmpty ? "Applied" : status.message, seconds: 3)
            sentBank = nil
        case "failed":
            lastRebuild = status.token
            rebuildInFlight = false
            flash(status.message.isEmpty ? "Couldn't rebuild the Pigments" : status.message, seconds: 5, warning: true)
        default:
            break
        }
    }

    /// A deferred browser load finished or failed; Live says why.
    func loadNotice(_ text: String) { flash(text, seconds: 4) }

    // MARK: - Save

    /// Asks for the name of a patch being saved (the host shows a sheet with the suggestion filled in); answering nil
    /// cancels. Unset (tests), the suggestion is used as is.
    var askName: ((String, @escaping (String?) -> Void) -> Void)?

    /// Saves what Live is playing as a user patch. Staged edits are not part of that sound, so with edits staged the
    /// first press warns and a second press within 8 s saves without them.
    func save() {
        guard isActive, let device, let backend, let binding else { return }
        guard binding.hasState, let base = binding.archive else {
            flash("Make it editable first · D8", warning: true)
            return
        }
        guard !rebuildInFlight else { return }
        if !staged.isEmpty, !confirmed(.save) {
            pendingConfirm = PendingConfirm(action: .save, until: now().addingTimeInterval(8))
            let n = staged.count
            flash("\(n) staged change\(n == 1 ? " isn't" : "s aren't") saved · Apply first, or SAVE again without", seconds: 8, warning: true)
            return
        }
        pendingConfirm = nil
        let key = deviceKey
        let generic = device.rack.isEmpty || device.rack.hasPrefix("MK3 Pigments") || device.rack == "Pigments"
        let suggested = generic ? "Pigments \(datestamp())" : device.rack
        // The browser's Type tags come from the preset this sound started as (none for an Init).
        let types = (backend.preset(matchingRackName: device.rack)?.types ?? []).filter { $0 != "Init" }
        let write: (String) -> Void = { [weak self] name in
            guard let self, self.deviceKey == key else { return }
            self.flash("Saving…", seconds: 10)
            self.onChange()
            self.readAll { [weak self] values in
                guard let self, self.deviceKey == key else { return }
                guard let values, let archive = self.updatedArchive(from: base, values: values, binding: binding, includeStaged: false) else {
                    self.flash("Couldn't read the device · try again", warning: true)
                    self.onChange()
                    return
                }
                do {
                    _ = try backend.saveUserPatch(name: name, archive: archive.serialized(), macroNames: binding.macroNames,
                                                  types: types, boost: binding.boost, libraryRoot: self.libraryRoot)
                    // The Rack takes the patch's name, so the next Save suggests it and the browser finds its tags.
                    self.send("pigments.rename", self.targeted(["name": name]))
                    self.flash("Saved \(name) · Browser › User", seconds: 4)
                } catch {
                    self.flash("Couldn't save: \(error)", warning: true)
                }
                self.onChange()
            }
        }
        guard let askName else { return write(suggested) }
        flash("Name the patch on the Mac", seconds: 30)
        askName(suggested) { [weak self] answer in
            guard let self else { return }
            let name = (answer ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else {
                self.flash("Save cancelled")
                self.onChange()
                return
            }
            write(name)
        }
    }

    // MARK: - Snapshots and randomize

    func storeSnapshot() {
        guard isActive else { return }
        let slot = session.nextStore
        let key = deviceKey
        readAll { [weak self] values in
            guard let self, self.deviceKey == key else { return }
            guard let values else {
                self.flash("Couldn't read the device", warning: true)
                self.onChange()
                return
            }
            self.session.snapshots[slot] = values
            self.session.nextStore = (slot + 1) % 2
            self.flash("Stored snapshot \(slot == 0 ? "A" : "B")")
            self.onChange()
        }
    }

    /// MACRO: apply snapshot A, then B on the next press. Knob 8 then blends A to B.
    func recallSnapshot() {
        guard isActive else { return }
        let have = session.snapshots.indices.filter { session.snapshots[$0] != nil }
        guard !have.isEmpty else {
            flash("No snapshot yet · SHIFT + MACRO stores one")
            return
        }
        let next: Int
        if let last = session.lastRecalled, have.count > 1 { next = have.first { $0 != last } ?? have[0] } else { next = have[0] }
        session.lastRecalled = next
        if let values = session.snapshots[next] { sendValues(values) }
        overlay.blendOpen = session.snapshots[0] != nil && session.snapshots[1] != nil
        overlay.blendFraction = next == 0 ? 0 : 1
        scheduleBlendClose()
        flash("Snapshot \(next == 0 ? "A" : "B")" + (overlay.blendOpen ? " · knob 8 blends A to B" : ""))
    }

    private func scheduleBlendClose() {
        blendToken += 1
        let token = blendToken
        schedule(4) { [weak self] in
            guard let self, self.blendToken == token, self.overlay.blendOpen else { return }
            self.overlay.blendOpen = false
            self.onChange()
        }
    }

    private func turnBlend(delta: Int, span: Int) {
        guard session.snapshots[0] != nil, session.snapshots[1] != nil else { return }
        overlay.blendFraction = max(0, min(1, overlay.blendFraction + Double(delta) / Double(max(1, span))))
        scheduleBlendClose()
        // Encoder ticks come far faster than Live takes writes: send the latest blend at most every `blendInterval`.
        guard !overlay.blendFlushPending else { return }
        overlay.blendFlushPending = true
        let key = deviceKey
        let epoch = sessionEpoch
        schedule(Self.blendInterval) { [weak self] in
            guard let self, self.deviceKey == key, self.sessionEpoch == epoch else { return }
            self.overlay.blendFlushPending = false
            self.sendBlend()
        }
    }

    /// Only the parameters that differ between A and B move.
    private func sendBlend() {
        guard isActive, let a = session.snapshots[0], let b = session.snapshots[1] else { return }
        var blended = [Int: Double]()
        for (index, from) in a {
            guard let to = b[index], abs(to - from) > 1e-6 else { continue }
            blended[index] = from + (to - from) * overlay.blendFraction
        }
        sendValues(blended)
        onChange()
    }

    private func sendValues(_ values: [Int: Double]) {
        absorb(values, complete: false)
        let sorted = values.sorted { $0.key < $1.key }
        guard !sorted.isEmpty else { return }
        send("pigments.set", targeted(["values": sorted.map { [$0.key as Any, $0.value as Any] }]))
    }

    /// Names VARIATION leaves alone: switches and choices, pitch, levels and timing. Matched after the engine prefix
    /// (`Wavetable 1 `, `Sample 1 `), which would otherwise hide whole engines.
    private static let keepNames = try! NSRegularExpression(
        pattern: "On/Off|Bypass|Mode|Type|Sync|Octave|Voices|Chord|Source|Master|Volume|Vol$|Output|Pan$|Prog|Select|Retrig|Legato|"
            + "Glide|Mono|Bend|\\bCoarse\\b|\\bFine\\b|\\bTune\\b|Transpose|Polarity|Pick|Current Sample|Hi-pass|Lo-pass|Quantize|Section|^Unison$",
        options: [.caseInsensitive])
    private static let enginePrefix = try! NSRegularExpression(pattern: "^(Wavetable|Sample|Analog|Harmonic|Modal) \\d ")
    /// Archive keys of on/off switches whose names don't say so (`LFO1_Unipolar`, `Env1_ReleaseLink`, `…_LoopOn`).
    private static let switchKeys = try! NSRegularExpression(pattern: "(On|OnOff|Unipolar|Bipolar|Link|LinkTimes)$")

    /// Whether VARIATION leaves `param` where it is.
    static func variationKeeps(_ param: CatalogParam) -> Bool {
        let full = NSRange(param.name.startIndex..., in: param.name)
        let name = enginePrefix.stringByReplacingMatches(in: param.name, range: full, withTemplate: "")
        if keepNames.firstMatch(in: name, range: NSRange(name.startIndex..., in: name)) != nil { return true }
        guard let key = param.key else { return false }
        return switchKeys.firstMatch(in: key, range: NSRange(key.startIndex..., in: key)) != nil
    }

    /// VARIATION: nudge the continuous parameters of the current section around where they are.
    func randomizeSection() {
        guard isActive, let section = currentSection else { return }
        let key = deviceKey
        readAll { [weak self] values in
            guard let self, self.deviceKey == key, !self.rebuildInFlight else { return }
            guard let values else {
                self.flash("Couldn't read the device", warning: true)
                self.onChange()
                return
            }
            var changes = [Int: Double]()
            for page in section.subpages {
                for case let .live(index, param)? in page.slots {
                    if Self.variationKeeps(param) { continue }
                    guard let current = values[index] else { continue }
                    let jitter = (self.random() * 2 - 1) * 0.2
                    changes[index] = max(0, min(1, current + jitter))
                }
            }
            self.sendValues(changes)
            self.flash("Varied \(section.title)")
            self.onChange()
        }
    }

    // MARK: - Footer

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
        if rebuildInFlight { return ("Applying… Edits made in Pigments' window aren't kept", false) }
        if let section = currentSection, edits.hiddenWanted.contains(section.id), staged.isEmpty {
            return (hiddenHint, true)
        }
        if !staged.isEmpty {
            let apply = d8OpensMenu ? "D8 › Apply" : "D8 Apply"
            return ("\(staged.count) change\(staged.count == 1 ? "" : "s") · \(apply) · SHIFT+D8 Discard", false)
        }
        if let binding {
            if case .mapped(let reason) = binding.origin { return ("\(reason) · D8 Make editable", false) }
            if device?.nested == true { return ("Inside your own Rack · parameters only", false) }
            if backend?.structuralEditsAllowed != true { return ("Structure editing is off for this Pigments version", false) }
        }
        return ("", false)
    }

    // MARK: - Faces

    private var hiddenHint: String {
        d8OpensMenu ? "Not in window · D8 › Add to window" : "Not in window · D8 adds it"
    }

    /// D8 opens the Structure menu wherever the section has structure choices, even with edits staged.
    private var d8OpensMenu: Bool {
        guard let binding, binding.hasState || !staged.isEmpty else { return false }
        return structureBlocker() == nil && !sectionMenuItems().isEmpty
    }

    private func d8Label() -> String {
        if rebuildInFlight { return "Working…" }
        if menuOpen { return "Close" }
        if d8OpensMenu { return "Structure" }
        if !staged.isEmpty { return "Apply" }
        if binding?.hasState == false { return "Make editable" }
        if let id = currentSection?.id, edits.hiddenWanted.contains(id) { return "Add to window" }
        return ""
    }

    // MARK: - Drawings

    /// Remembers values for the drawings. `complete` marks a read of the whole window.
    private func absorb(_ byIndex: [Int: Double], complete: Bool) {
        guard let binding else { return }
        for (index, value) in byIndex {
            if let param = binding.paramAtIndex[index] { session.valueCache[param.id] = value }
        }
        if complete { session.valuesReadAt = now() }
    }

    /// A row belongs to a parameter when Live's label starts like the parameter's name (Macros are renamed per preset), so
    /// rows still showing the previous sub-page never land on the wrong parameter.
    static func rowMatches(_ label: String, _ param: CatalogParam) -> Bool {
        if CatalogParam.isMacro(param.name) { return !label.isEmpty }
        let a = label.lowercased()
        guard !a.isEmpty else { return false }
        // Live shows the VST3's name, which differs from the catalog's for some (`Env Amp Attack` for `Env VCA Attack`).
        return Set([param.name.lowercased(), liveName(param.name).lowercased()]).contains { b in
            b.hasPrefix(a) || a.hasPrefix(b) || a.prefix(8) == b.prefix(8)
        }
    }

    private func absorbRows(_ rows: [ControlPage.Row]) {
        guard device?.scope == "device", !rebuildInFlight, let page = currentSubpage else { return }
        for (knob, slot) in page.slots.enumerated() {
            guard case let .live(_, param)? = slot, rows.indices.contains(knob), let norm = rows[knob].norm,
                  Self.rowMatches(rows[knob].label, param) else { continue }
            session.valueCache[param.id] = norm
        }
    }

    private static let drawnSections = Set([
        "envAmp", "env2", "env3", "filter1", "filter2", "lfo1", "lfo2", "lfo3", "engine1", "engine2", "arp",
        "func1", "func2", "func3", "rand1", "rand2", "rand3", "comb1", "comb2", "comb3"
    ] + WindowCompiler.fxSections)

    /// A drawing reads parameters from every sub-page of its section, but only the visible one arrives with the knob rows.
    /// Read on section entry, then absorb the rows pushed by Live.
    private func refreshValuesIfNeeded() {
        guard isActive, !rebuildInFlight, pendingRead == nil, let section = currentSection, section.subpages.count > 1,
              Self.drawnSections.contains(section.id), now().timeIntervalSince(session.valuesReadAt) > 4 else { return }
        readAll { _ in }
    }

    /// Archive key -> parameter id for the section's window.
    private func keyMap(_ section: WindowSection) -> [String: Int] {
        if let cached = session.keyIDs[section.id] { return cached }
        var map = [String: Int]()
        for page in section.subpages {
            for slot in page.slots {
                if let param = slot?.param, let key = param.key { map[key] = param.id }
            }
        }
        session.keyIDs[section.id] = map
        return map
    }

    private func visualization() -> PigmentsEditorView.Visualization {
        guard let section = currentSection else { return .init() }
        return PigmentsDrawingBuilder(section: section, page: currentSubpage?.title ?? "", archive: binding?.archive,
                                      structure: binding?.structure, staged: staged, keyIDs: keyMap(section), valueCache: session.valueCache,
                                      routes: effectiveRoutes(), catalog: catalog, currentWavetable: currentWavetable,
                                      currentWave: currentWave).visualization()
    }

    /// One arc per routed source, strongest first; the tile draws at most four.
    private func ringColors(for param: CatalogParam) -> [PigmentsEditorView.Ring] {
        let list = routes(to: param)
        guard !list.isEmpty else { return [] }
        let rings = list.map { route in
            PigmentsEditorView.Ring(color: catalog?.sourceByToken[route.id.source]?.color ?? "internal",
                                    staged: route.staged, amount: route.amount)
        }
        return rings.sorted { abs($0.amount - 0.5) > abs($1.amount - 0.5) }
    }

    private func tile(for slot: WindowSlot?, knob: Int, rows: [ControlPage.Row]) -> PigmentsEditorView.Tile {
        guard let slot else { return PigmentsEditorView.Tile() }
        let isTarget = target?.knob == knob && target?.param == slot.param
        var label = slot.param.name
        if CatalogParam.isMacro(label), let n = Int(label.suffix(1)), let names = binding?.macroNames, names.indices.contains(n - 1) { label = names[n - 1] }
        else if let page = currentSubpage, page.slots.filter({ $0?.param.name == slot.param.name }).count > 1 {
            label = Self.distinctLabel(slot.param)
        }
        switch slot {
        case .hidden:
            var tile = PigmentsEditorView.Tile(state: .hidden, label: label, target: isTarget, rings: ringColors(for: slot.param))
            if overlay.modAssignHeld, isTarget, let id = edits.activeRoute, let route = routes(to: slot.param).first(where: { $0.id == id }) {
                tile.value = "\(sourceLabel(id.source)) \(Self.amountText(route.amount))"
            }
            return tile
        case .live:
            // Rows still showing the previous sub-page don't put their values under the new labels.
            let row = rows.indices.contains(knob) && Self.rowMatches(rows[knob].label, slot.param) ? rows[knob] : nil
            var value = row?.value ?? ""
            if overlay.modAssignHeld, isTarget, let id = edits.activeRoute, let route = routes(to: slot.param).first(where: { $0.id == id }) {
                value = "\(sourceLabel( id.source)) \(Self.amountText(route.amount))"
            }
            return PigmentsEditorView.Tile(state: .live, label: label, value: value, norm: row?.norm ?? 0,
                                           bipolar: row?.bipolar == true, target: isTarget, rings: ringColors(for: slot.param))
        }
    }

    /// Two knobs of one sub-page with the same name (`Sync Rate` x2): the words of the archive key the name lacks.
    static func distinctLabel(_ param: CatalogParam) -> String {
        guard let tail = param.key?.split(separator: "_").last else { return param.name }
        let words = String(tail).replacingOccurrences(of: "([a-z])([A-Z])", with: "$1 $2", options: .regularExpression)
            .split(separator: " ").map(String.init)
        let known = Set(param.name.lowercased().split(separator: " ").map(String.init))
        let extra = words.filter { !known.contains($0.lowercased()) }
        return extra.isEmpty ? param.name : extra.joined(separator: " ")
    }

    private func chips(page: Int) -> [PigmentsEditorView.Chip] {
        let list = routes(to: target?.param ?? CatalogParam(id: -1, name: ""))
        return sources(page: page).map { source in
            guard let source else { return PigmentsEditorView.Chip(label: "", color: "") }
            let route = list.first { $0.id.source == source.token }
            return PigmentsEditorView.Chip(label: source.label, color: source.color ?? "internal", routed: route != nil,
                                           active: route != nil && route?.id == edits.activeRoute,
                                           amount: route.map { Self.amountText($0.amount) } ?? "")
        }
    }

    /// D1-D7 are the section's sub-pages, D8 Structure / Apply / Make editable.
    func buttonLabels() -> [String] {
        let pages = currentSection?.subpages ?? []
        return (0..<7).map { pages.indices.contains($0) ? pages[$0].title : "" } + [d8Label()]
    }

    func view(rows: [ControlPage.Row], touched: Set<Int> = [], shift: Bool = false) -> PigmentsEditorView {
        absorbRows(rows)
        guard let section = currentSection else {
            return PigmentsEditorView(footer: footer().0, footerWarning: footer().1)
        }
        let all = sections
        let groups = Self.groupOrder.filter { group in all.contains { $0.group == group } }
        let labels = buttonLabels()
        let hidden = section.hiddenCount
        var sectionDetail = "\(sectionIndex + 1) of \(all.count)"
        if hidden > 0 { sectionDetail += " · \(hidden) hidden" }
        let (text, warning) = footer()
        var view = PigmentsEditorView(
            groups: groups, activeGroup: groups.firstIndex(of: section.group) ?? 0, sectionTitle: section.title,
            sectionDetail: sectionDetail, buttonLabels: labels, activeButton: section.subpages.isEmpty ? nil : subpageIndex,
            visualization: visualization(),
            tiles: (0..<8).map { tile(for: slot(at: $0), knob: $0, rows: rows) }, footer: text, footerWarning: warning)
        if overlay.modAssignHeld {
            view.modTarget = target.map { "\($0.param.name)" }
            view.modPage = shift ? 1 : 0
            view.chips = chips(page: view.modPage)
            if let param = target?.param {
                let list = routes(to: param)
                view.modRoutes = list.isEmpty ? "No routes yet · tap a pad to add one"
                    : list.map { "\(sourceLabel( $0.id.source)) \(Self.amountText($0.amount))" }.joined(separator: " · ")
            }
        } else if menuOpen {
            let items = menuItems()
            view.menuTitle = "\(section.title) · Structure"
            view.menuRows = items.indices.map { i in
                let info = detail(for: items[i])
                let picked = overlay.menu?.picker
                return PigmentsEditorView.MenuRow(title: items[i].title, detail: info.text, selected: picked == nil && i == (overlay.menu?.index ?? 0),
                                                  staged: info.staged)
            }
            if let picked = overlay.menu?.picker {
                view.menuTitle = "\(picked.item.title) · turn to choose, push to stage"
                view.menuRows = picked.options.indices.map {
                    PigmentsEditorView.MenuRow(title: picked.options[$0], selected: $0 == picked.index)
                }
                view.menuHint = "Push or tilt right stages · tilt left or D8 goes back"
            } else {
                view.menuHint = "Turn the 4-D to choose · push to open or stage · tilt left or D8 closes"
            }
        }
        view.d8Highlighted = d8Highlighted
        if overlay.blendOpen, session.snapshots[0] != nil, session.snapshots[1] != nil {
            view.blend = PigmentsEditorView.Blend(fraction: overlay.blendFraction,
                                                  label: "A ◀ \(Int((overlay.blendFraction * 100).rounded()))% ▶ B")
        }
        return view
    }

    // MARK: - Pad lights while SAMPLING is held

    static func lightColor(_ group: String?) -> MK3ColorGroup {
        switch group {
        case "key": return .magenta
        case "env": return .orange
        case "lfo": return .yellow
        case "func": return .green
        case "rand": return .purple
        case "comb": return .red
        case "macro": return .cyan
        case "internal": return .white
        default: return .off
        }
    }

    /// The colour and brightness of printed pad `printed` (0 is bottom left) while SAMPLING is held.
    func padLight(printed: Int, page: Int) -> (MK3ColorGroup, MK3Brightness) {
        let list = sources(page: page)
        guard list.indices.contains(printed), let source = list[printed] else { return (.off, .dim) }
        let routed = target.map { param in routes(to: param.param).contains { $0.id.source == source.token } } ?? false
        return (Self.lightColor(source.color), routed ? .bright : .dimFlash)
    }

    /// Whether D1-D8 are lit and which one is the active sub-page, for the button LEDs.
    func softLights() -> (enabled: Set<Int>, active: Int?) {
        guard let section = currentSection else { return ([7], nil) }
        var enabled = Set(section.subpages.indices.filter { $0 < 7 })
        if !d8Label().isEmpty { enabled.insert(7) }
        return (enabled, subpageIndex)
    }

    var d8Highlighted: Bool { !staged.isEmpty || menuOpen || rebuildInFlight }
}
