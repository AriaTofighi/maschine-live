import Foundation

/// One of the eight slots on a sub-page.
public enum WindowSlot: Equatable {
    /// In the device's parameter list. `index` is the Live `device.parameters` index (window position + 1).
    case live(index: Int, param: CatalogParam)
    /// Belongs on this page but did not fit the window ("Not in window").
    case hidden(param: CatalogParam)

    public var param: CatalogParam {
        switch self {
        case .live(_, let p), .hidden(let p): return p
        }
    }

    public var liveIndex: Int? {
        if case .live(let i, _) = self { return i }
        return nil
    }
}

public struct WindowSubpage: Equatable {
    public var title: String
    /// Always 8 long; nil where the sub-page has no parameter.
    public var slots: [WindowSlot?]
}

public struct WindowSection: Equatable {
    public var id: String
    public var title: String
    public var group: String
    public var subpages: [WindowSubpage]

    public var hiddenCount: Int {
        subpages.reduce(0) { $0 + $1.slots.reduce(0) { $0 + (isHidden($1) ? 1 : 0) } }
    }

    private func isHidden(_ slot: WindowSlot?) -> Bool {
        if case .hidden = slot { return true }
        return false
    }
}

/// Up to 128 parameters Live is told to expose, and the section / sub-page layout the host draws from the full catalog.
public struct PigmentsWindow: Equatable {
    /// In `ParameterSettings` order. Live's `device.parameters[position + 1]` (index 0 is Device On).
    public var params: [CatalogParam]
    public var sections: [WindowSection]
    public var limit: Int

    public func hiddenCount(section id: String) -> Int {
        sections.first { $0.id == id }?.hiddenCount ?? 0
    }

    public func index(ofParamId id: Int) -> Int? {
        params.firstIndex { $0.id == id }.map { $0 + 1 }
    }

    public func section(_ id: String) -> WindowSection? { sections.first { $0.id == id } }
}

public enum WindowCompiler {
    /// Slot `k` (1...9) of the archive's `FX<k>_*` keys is this catalog section.
    public static let fxSections = ["fxA1", "fxA2", "fxA3", "fxB1", "fxB2", "fxB3", "fxAux1", "fxAux2", "fxAux3"]

    // MARK: - Public entry points

    /// Chooses the parameters worth exposing for `structure`, in priority order, up to `limit`. Deterministic.
    public static func compile(structure: PigmentsStructure, catalog: PigmentsCatalog, limit: Int = 128, boost: Set<String> = []) -> PigmentsWindow {
        let ctx = Context(structure: structure, catalog: catalog)
        var picker = Picker(limit: limit)

        // 0. Sections the user asked for (a hidden parameter was touched).
        for id in catalog.sections.map(\.id) where boost.contains(id) { picker.add(ctx.fit(id)) }

        // 1. Macros and globals.
        picker.add(ctx.fit("global"))
        // 2. Active engines, for their type.
        for n in 1...2 where !structure.engineBypassed(n) { picker.add(ctx.fit("engine\(n)")) }
        // 3. Utility, when it is on.
        if structure.utilityOn { picker.add(ctx.fit("utility")) }
        // 4. Filters (not bypassed) and the routing between them.
        for n in 1...2 where !structure.filterBypassed(n) { picker.add(ctx.fit("filter\(n)")) }
        picker.add(ctx.fit("routing"))
        // 5. Amp envelope.
        picker.add(ctx.fit("envAmp"))
        // 6. Parameters that are modulated, then the modulators that modulate them (one parameter per modulator per turn).
        picker.add(ctx.routedDestinationParams())
        picker.add(roundRobin(ctx.routedSections().map { ctx.fit($0) }))
        // 7. Non-bypassed FX slots, for their type, one parameter per slot per turn.
        let fxSlots = (1...9).filter { slot in
            guard !structure.fxBypassed(slot), let type = structure.fxType(slot: slot) else { return false }
            return type != "None"
        }
        picker.add(roundRobin(fxSlots.map { ctx.fit(fxSections[$0 - 1]) }))
        // 8. Default modulators when there is room.
        for id in ["env2", "env3", "lfo1"] { picker.add(ctx.fit(id)) }
        // 9. Everything else that fits, most important first.
        picker.add(ctx.remaining(excluding: picker.chosenIds))

        return layout(chosen: picker.chosen, ctx: ctx, limit: limit)
    }

    /// The static window for a Pigments with no known state: globals, Wavetable engines, Classic filters, envelopes,
    /// LFOs, then every FX slot's Dry/Wet.
    public static func defaultWindow(catalog: PigmentsCatalog, limit: Int = 128) -> PigmentsWindow {
        let wavetable = catalog.enums.engineTypes.first { $0.name.localizedCaseInsensitiveContains("wavetable") }?.name ?? catalog.enums.engineTypes.first?.name
        let classic = catalog.enums.filterTypes.first { $0.name.localizedCaseInsensitiveContains("classic") }?.name
            ?? catalog.enums.filterTypes.first { $0.name.localizedCaseInsensitiveContains("multimode") }?.name
            ?? catalog.enums.filterTypes.first?.name
        let structure = PigmentsStructure(engineTypes: [wavetable, wavetable], filterTypes: [classic, classic],
                                          fxTypes: Array(repeating: nil, count: 9))
        let ctx = Context(structure: structure, catalog: catalog)
        var picker = Picker(limit: limit)
        picker.add(ctx.fit("global"))
        for id in ["engine1", "engine2", "filter1", "filter2", "routing", "envAmp", "env2", "env3", "lfo1", "lfo2", "lfo3"] { picker.add(ctx.fit(id)) }
        let dryWet = fxSections.flatMap { id in
            catalog.params.filter { $0.section == id && $0.writable && $0.name.contains("Dry/Wet") }
        }
        picker.add(dryWet)
        picker.add(ctx.remaining(excluding: picker.chosenIds))
        return layout(chosen: picker.chosen, ctx: ctx, limit: limit)
    }

    // MARK: - Selection

    private struct Picker {
        let limit: Int
        var chosen = [CatalogParam]()
        var chosenIds = Set<Int>()

        init(limit: Int) { self.limit = max(0, limit) }

        mutating func add(_ params: [CatalogParam]) {
            for p in params {
                if chosen.count >= limit { return }
                if chosenIds.insert(p.id).inserted { chosen.append(p) }
            }
        }
    }

    /// Takes the first parameter of every list, then the second of every list, and so on.
    private static func roundRobin(_ lists: [[CatalogParam]]) -> [CatalogParam] {
        var out = [CatalogParam]()
        let longest = lists.map(\.count).max() ?? 0
        for rank in 0..<longest {
            for list in lists where rank < list.count { out.append(list[rank]) }
        }
        return out
    }

    private struct Context {
        let structure: PigmentsStructure
        let catalog: PigmentsCatalog
        let candidates: [CatalogParam]
        let bySection: [String: [CatalogParam]]

        init(structure: PigmentsStructure, catalog: PigmentsCatalog) {
            self.structure = structure
            self.catalog = catalog
            var typeOfSlot = [String: String?]()
            for n in 1...2 {
                typeOfSlot["engine\(n)"] = .some(structure.engineType(n))
                typeOfSlot["filter\(n)"] = .some(structure.filterType(n))
            }
            for (i, id) in WindowCompiler.fxSections.enumerated() { typeOfSlot[id] = .some(structure.fxType(slot: i + 1)) }
            for n in 1...3 { typeOfSlot["rand\(n)"] = .some(structure.randomType(n)) }
            let fits = catalog.params.filter { p in
                guard p.writable, p.section != nil else { return false }
                guard let r = p.requires, let slot = r.slot else { return true }
                guard let types = r.types else { return true }
                guard let current = typeOfSlot[slot] ?? nil else { return false }
                return types.contains(current)
            }
            let ordered = fits.sorted { a, b in WindowCompiler.paramOrder(a, b, catalog) }
            candidates = ordered
            bySection = Dictionary(grouping: ordered) { $0.section ?? "" }
        }

        /// Parameters of a section that exist for this structure, most important first.
        func fit(_ section: String) -> [CatalogParam] { bySection[section] ?? [] }

        func remaining(excluding used: Set<Int>) -> [CatalogParam] { candidates.filter { !used.contains($0.id) } }

        func routedDestinationParams() -> [CatalogParam] {
            let tokens = structure.routedDestinations
            var ids = Set<Int>()
            for token in tokens {
                guard let d = catalog.destinationByToken[token] else { continue }
                if let id = d.paramId { ids.insert(id); continue }
                // `FX<k> Mod<N>` drives a different parameter per effect type of slot k.
                if let byType = d.paramIdByType, d.token.hasPrefix("FX"),
                   let k = Int(d.token.dropFirst(2).prefix { $0.isNumber }),
                   let type = structure.fxType(slot: k), let id = byType[type] { ids.insert(id) }
            }
            return candidates.filter { ids.contains($0.id) }.sorted { $0.id < $1.id }
        }

        /// Sections of the modulators that have at least one route, in catalog order.
        func routedSections() -> [String] {
            let wanted = Set(structure.routedSources.compactMap { WindowCompiler.modulatorSection(forSource: $0, catalog: catalog) })
            return catalog.sections.map(\.id).filter { wanted.contains($0) }
        }
    }

    /// The section of the modulator behind a mod matrix source token: `LFO 2` -> `lfo2`, `Env VCA` -> `envAmp`,
    /// `Env 3` -> `env3`, `Func 1` -> `func1`, `Turing`/`S&H`/`Binary` -> `rand1`/`rand2`/`rand3`, `Comb 3` -> `comb3`.
    /// The catalog label (`Function 1`, `Random 2`, `Env Amp`) is tried first, then the token itself.
    static func modulatorSection(forSource token: String, catalog: PigmentsCatalog? = nil) -> String? {
        var names = [token]
        if let label = catalog?.sourceByToken[token]?.label { names.insert(label, at: 0) }
        for name in names {
            let lower = name.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "&" }
            switch lower {
            case "envamp", "envvca": return "envAmp"
            case "turing": return "rand1"
            case "s&h", "sh": return "rand2"
            case "binary": return "rand3"
            default: break
            }
            guard let n = lower.last, n.isNumber, let digit = Int(String(n)), (1...3).contains(digit) else { continue }
            if lower.hasPrefix("lfo") { return "lfo\(digit)" }
            if lower.hasPrefix("env") { return digit == 1 ? "envAmp" : "env\(digit)" }
            if lower.hasPrefix("func") { return "func\(digit)" }
            if lower.hasPrefix("rand") { return "rand\(digit)" }
            if lower.hasPrefix("comb") { return "comb\(digit)" }
        }
        return nil
    }

    /// Catalog priority, then where the parameter sits on its page.
    private static func paramOrder(_ a: CatalogParam, _ b: CatalogParam, _ catalog: PigmentsCatalog) -> Bool {
        let pa = a.priority ?? 1000
        let pb = b.priority ?? 1000
        if pa != pb { return pa < pb }
        let sa = catalog.sectionIndex(a.section ?? "")
        let sb = catalog.sectionIndex(b.section ?? "")
        if sa != sb { return sa < sb }
        let ua = catalog.subpageIndex(of: a)
        let ub = catalog.subpageIndex(of: b)
        if ua != ub { return ua < ub }
        let oa = a.order ?? 99
        let ob = b.order ?? 99
        if oa != ob { return oa < ob }
        return a.id < b.id
    }

    // MARK: - Layout

    /// Restore the exact ParameterSettings order saved alongside a managed Rack.
    public static func restore(params: [CatalogParam], structure: PigmentsStructure, catalog: PigmentsCatalog) -> PigmentsWindow {
        layout(chosen: params, ctx: Context(structure: structure, catalog: catalog), limit: max(128, params.count), preserveOrder: true)
    }

    private static func layout(chosen: [CatalogParam], ctx: Context, limit: Int, preserveOrder: Bool = false) -> PigmentsWindow {
        let catalog = ctx.catalog
        // Device order: Macro 1-4 first (the host's sanity check skips them because Pigments renames them), then catalog layout.
        let chosenIds = Set(chosen.map(\.id))
        func isMacro(_ p: CatalogParam) -> Bool { CatalogParam.isMacro(p.name) }
        var positions = [Int: Int]()
        var sections = [WindowSection]()
        var ordered = [CatalogParam]()

        var layouts = [(section: PigmentsCatalog.Section, subpages: [(title: String, slots: [CatalogParam?])])]()
        for section in catalog.sections {
            let params = ctx.fit(section.id)
            guard !params.isEmpty else { continue }
            var titles = [String]()
            var groups = [[CatalogParam]]()
            for p in params.sorted(by: { a, b in
                let ua = catalog.subpageIndex(of: a), ub = catalog.subpageIndex(of: b)
                if ua != ub { return ua < ub }
                if (a.order ?? 99) != (b.order ?? 99) { return (a.order ?? 99) < (b.order ?? 99) }
                return a.id < b.id
            }) {
                let title = p.subpage ?? "Main"
                if let i = titles.firstIndex(of: title) {
                    groups[i].append(p)
                } else {
                    titles.append(title)
                    groups.append([p])
                }
            }
            var pages = [(title: String, slots: [CatalogParam?])]()
            for (title, group) in zip(titles, groups) {
                var remaining = group
                var part = 1
                while !remaining.isEmpty {
                    var slots = [CatalogParam?](repeating: nil, count: 8)
                    var leftover = [CatalogParam]()
                    for p in remaining {
                        if let o = p.order, (0..<8).contains(o), slots[o] == nil {
                            slots[o] = p
                        } else {
                            leftover.append(p)
                        }
                    }
                    var overflow = [CatalogParam]()
                    for p in leftover {
                        if let free = slots.firstIndex(where: { $0 == nil }) { slots[free] = p } else { overflow.append(p) }
                    }
                    pages.append((part == 1 ? title : "\(title) \(part)", slots))
                    remaining = overflow
                    part += 1
                }
            }
            layouts.append((section, pages))
        }

        if preserveOrder {
            ordered = chosen
        } else {
            for layout in layouts {
                for page in layout.subpages {
                    for case let p? in page.slots where chosenIds.contains(p.id) && positions[p.id] == nil {
                        positions[p.id] = -1
                        ordered.append(p)
                    }
                }
            }
            // Chosen parameters the layout could not place (no section) still need a device position.
            for p in chosen where positions[p.id] == nil {
                positions[p.id] = -1
                ordered.append(p)
            }
            let macros = ordered.filter(isMacro).sorted { $0.name < $1.name }
            ordered = macros + ordered.filter { !isMacro($0) }
            ordered = Array(ordered.prefix(limit))
        }
        for (i, p) in ordered.enumerated() { positions[p.id] = i + 1 }

        for layout in layouts {
            let pages = layout.subpages.map { page in
                WindowSubpage(title: page.title, slots: page.slots.map { slot -> WindowSlot? in
                    guard let p = slot else { return nil }
                    if let index = positions[p.id], index > 0 { return .live(index: index, param: p) }
                    return .hidden(param: p)
                })
            }
            sections.append(WindowSection(id: layout.section.id, title: layout.section.title, group: layout.section.group, subpages: pages))
        }
        return PigmentsWindow(params: ordered, sections: sections, limit: limit)
    }
}
