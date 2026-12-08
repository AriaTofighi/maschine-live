import Foundation

public enum PigmentsTypeKind: String {
    case engine, filter, fx, random

    public func items(in catalog: PigmentsCatalog, version: [Int]?) -> [String] {
        PigmentsCatalog.items(catalog.enumVersions[rawValue + "Types"], version: version)
    }
}

/// One mod matrix route: `Modulations_<Destination>_<Source>_Amount`.
public struct PigmentsRoute: Equatable, Hashable {
    public var destination: String
    public var source: String
    public var amount: Double
    public var sideChainAmount: Double?

    public var key: String { "Modulations_\(destination)_\(source)_Amount" }

    public init(destination: String, source: String, amount: Double, sideChainAmount: Double? = nil) {
        self.destination = destination
        self.source = source
        self.amount = amount
        self.sideChainAmount = sideChainAmount
    }
}

/// What a Pigments state is made of: engine/filter/FX types, bypass flags, utility and routing. Everything the window
/// compiler needs to decide which parameters matter.
public struct PigmentsStructure: Equatable {
    public var archiveVersion: String?
    var engineTypes: [String?]
    var filterTypes: [String?]
    var fxTypes: [String?]
    var randomTypes: [String?] = [nil, nil, nil]
    var engineBypass: [Bool]
    var filterBypass: [Bool]
    var fxBypass: [Bool]
    public private(set) var utilityOn: Bool
    public private(set) var routes: [PigmentsRoute]
    public private(set) var macroNames: [String]

    public init(archive: PigmentsArchive, catalog: PigmentsCatalog) {
        archiveVersion = archive.version
        let version = archive.versionNumbers
        func type(_ key: String, _ kind: PigmentsTypeKind, _ list: [PigmentsCatalog.EnumValue]) -> String? {
            guard let v = archive.double(key) else { return nil }
            return Self.typeName(value: v, kind: kind, version: version, catalogList: list, catalog: catalog)
        }
        engineTypes = (1...2).map { type("Engine\($0)_ModuleType", .engine, catalog.enums.engineTypes) }
        filterTypes = (1...2).map { type("Filter\($0)_ModuleType", .filter, catalog.enums.filterTypes) }
        fxTypes = (1...9).map { type("FX\($0)_ModuleType", .fx, catalog.enums.fxTypes) }
        let randomNames = PigmentsTypeKind.random.items(in: catalog, version: nil)
        let randomList = catalog.enums.randomTypes ?? randomNames.enumerated().map {
            PigmentsCatalog.EnumValue(name: $1, value: Double($0) / Double(max(1, randomNames.count - 1)))
        }
        // A missing key means the module's default: Turing, Sample & Hold, Binary.
        randomTypes = (1...3).map { n in
            guard let v = archive.double("Random\(n)_ModuleType") else { return ["Turing", "Sample & Hold", "Binary"][n - 1] }
            return Self.typeName(value: v, kind: .random, version: version, catalogList: randomList, catalog: catalog)
        }
        engineBypass = (1...2).map { (archive.double("Engine\($0)_Bypass") ?? 0) >= 0.5 }
        filterBypass = (1...2).map { (archive.double("Filter\($0)_Bypass") ?? 0) >= 0.5 }
        fxBypass = (1...9).map { (archive.double("FX\($0)_Bypass") ?? 0) >= 0.5 }
        // `Utility_GlobalOnOff` and the per-source `OnOff` values are *bypass* switches (0 = running).
        // Missing keys mean defaults: global running, Osc and both Noise generators bypassed.
        let globalRunning = (archive.double("Utility_GlobalOnOff") ?? 0) < 0.5
        let sourceRunning = ["Utility_Osc_OnOff", "Utility_Noise1_OnOff", "Utility_Noise2_OnOff"].contains { (archive.double($0) ?? 1) < 0.5 }
        utilityOn = globalRunning && sourceRunning
        macroNames = (1...4).map { i in
            let raw = archive.blob("Macro\(i)_Name").flatMap { d -> String? in
                let bytes = [UInt8](d)
                let end = bytes.firstIndex(of: 0) ?? bytes.count
                return String(bytes: bytes[0..<end], encoding: .utf8)
            }?.trimmingCharacters(in: .whitespaces) ?? ""
            return raw.isEmpty ? "Macro \(i)" : raw
        }
        routes = Self.readRoutes(archive, catalog: catalog)
    }

    /// For the default window and tests.
    init(engineTypes: [String?], filterTypes: [String?], fxTypes: [String?], utilityOn: Bool = false, routes: [PigmentsRoute] = [],
         engineBypass: [Bool] = [false, false], filterBypass: [Bool] = [false, false], fxBypass: [Bool] = Array(repeating: false, count: 9),
         macroNames: [String] = (1...4).map { "Macro \($0)" }, archiveVersion: String? = nil) {
        self.archiveVersion = archiveVersion
        self.engineTypes = engineTypes
        self.filterTypes = filterTypes
        self.fxTypes = fxTypes
        self.engineBypass = engineBypass
        self.filterBypass = filterBypass
        self.fxBypass = fxBypass
        self.utilityOn = utilityOn
        self.routes = routes
        self.macroNames = macroNames
    }

    public func type(_ kind: PigmentsTypeKind, slot: Int) -> String? {
        switch kind {
        case .engine: return engineType(slot)
        case .filter: return filterType(slot)
        case .random: return randomType(slot)
        case .fx: return fxType(slot: slot)
        }
    }

    public func engineType(_ n: Int) -> String? { engineTypes.indices.contains(n - 1) ? engineTypes[n - 1] : nil }
    public func filterType(_ n: Int) -> String? { filterTypes.indices.contains(n - 1) ? filterTypes[n - 1] : nil }
    public func fxType(slot: Int) -> String? { fxTypes.indices.contains(slot - 1) ? fxTypes[slot - 1] : nil }
    public func randomType(_ n: Int) -> String? { randomTypes.indices.contains(n - 1) ? randomTypes[n - 1] : nil }
    public func engineBypassed(_ n: Int) -> Bool { engineBypass.indices.contains(n - 1) ? engineBypass[n - 1] : false }
    public func filterBypassed(_ n: Int) -> Bool { filterBypass.indices.contains(n - 1) ? filterBypass[n - 1] : false }
    public func fxBypassed(_ slot: Int) -> Bool { fxBypass.indices.contains(slot - 1) ? fxBypass[slot - 1] : false }

    public var routedSources: Set<String> { Set(routes.map(\.source)) }
    public var routedDestinations: Set<String> { Set(routes.map(\.destination)) }

    /// The value to store in the archive for `name` so Pigments reads it back as that type, given the version that
    /// saved the archive. Nil when the type does not exist in that version's list (an old archive cannot hold a type
    /// that was added later) or the catalog does not know the name.
    public func archiveValue(forType name: String, kind: PigmentsTypeKind, catalog: PigmentsCatalog) -> Double? {
        let list = Self.sortedList(kind, catalog)
        guard let position = list.firstIndex(where: { $0.name == name }) else { return nil }
        let current = kind.items(in: catalog, version: nil)
        guard !current.isEmpty else { return nil }
        let currentIndex = list.count == current.count ? position : Int((list[position].value * Double(current.count - 1)).rounded())
        guard current.indices.contains(currentIndex) else { return nil }
        let old = kind.items(in: catalog, version: archiveVersion.map { $0.split(separator: ".").compactMap { Int($0) } })
        guard old.count > 1, let oldIndex = old.lastIndex(of: current[currentIndex]) else { return nil }
        return Double(Float(oldIndex) / Float(old.count - 1))
    }

    // MARK: - Helpers

    private static func sortedList(_ kind: PigmentsTypeKind, _ catalog: PigmentsCatalog) -> [PigmentsCatalog.EnumValue] {
        let list: [PigmentsCatalog.EnumValue]
        switch kind {
        case .engine: list = catalog.enums.engineTypes
        case .filter: list = catalog.enums.filterTypes
        case .fx: list = catalog.enums.fxTypes
        case .random: list = catalog.enums.randomTypes ?? []
        }
        return list.sorted { $0.value < $1.value }
    }

    static func typeName(value: Double, kind: PigmentsTypeKind, version: [Int]?, catalogList: [PigmentsCatalog.EnumValue], catalog: PigmentsCatalog) -> String? {
        let old = kind.items(in: catalog, version: version)
        guard old.count > 1 else { return nil }
        let oldIndex = Int((value * Double(old.count - 1)).rounded())
        guard old.indices.contains(oldIndex) else { return nil }
        let current = kind.items(in: catalog, version: nil)
        guard let currentIndex = current.firstIndex(of: old[oldIndex]) else { return nil }
        let sorted = catalogList.sorted { $0.value < $1.value }
        if sorted.count == current.count { return sorted[currentIndex].name }
        let want = Double(currentIndex) / Double(max(1, current.count - 1))
        return sorted.min { abs($0.value - want) < abs($1.value - want) }.flatMap { abs($0.value - want) < 0.01 ? $0.name : nil }
    }

    private static func readRoutes(_ archive: PigmentsArchive, catalog: PigmentsCatalog) -> [PigmentsRoute] {
        let sourceTokens = catalog.modSources.map(\.token).sorted { $0.count > $1.count }
        var routes = [PigmentsRoute]()
        for key in archive.keys(prefix: "Modulations_") where key.hasSuffix("_Amount") && !key.hasSuffix("_SideChainAmount") {
            let middle = String(key.dropFirst("Modulations_".count).dropLast("_Amount".count))
            var destination = ""
            var source = ""
            if let token = sourceTokens.first(where: { middle.hasSuffix("_" + $0) }) {
                source = token
                destination = String(middle.dropLast(token.count + 1))
            } else if let split = middle.lastIndex(of: "_") {
                destination = String(middle[middle.startIndex..<split])
                source = String(middle[middle.index(after: split)...])
            } else {
                continue
            }
            guard !destination.isEmpty, !source.isEmpty, let amount = archive.double(key) else { continue }
            let side = archive.double("Modulations_\(destination)_\(source)_SideChainAmount")
            routes.append(PigmentsRoute(destination: destination, source: source, amount: amount, sideChainAmount: side))
        }
        return routes
    }
}

// MARK: - Re-stamping an archive as a newer version

extension PigmentsArchive {
    /// The same state, stamped as saved by `version`, with every module type (engines, filters, FX, Random) re-encoded
    /// into that version's enum scales. An archive saved by an old Pigments cannot hold types added later (Modal needs
    /// 5.80, Rage 6.1, Corroder 6.80); a re-stamped one can. Keys the old archive lacks stay missing, so Pigments gives
    /// them their defaults, as it does when it loads an old preset. Nil when the header has no version, or a type does
    /// not exist in the new scales.
    public func restamped(version newVersion: String, catalog: PigmentsCatalog) -> PigmentsArchive? {
        let before = PigmentsStructure(archive: self, catalog: catalog)
        var out = self
        guard out.setVersion(newVersion) else { return nil }
        let after = PigmentsStructure(archive: out, catalog: catalog)
        var keys: [(String, String?, PigmentsTypeKind)] = []
        keys += (1...2).map { ("Engine\($0)_ModuleType", before.engineType($0), .engine) }
        keys += (1...2).map { ("Filter\($0)_ModuleType", before.filterType($0), .filter) }
        keys += (1...9).map { ("FX\($0)_ModuleType", before.fxType(slot: $0), .fx) }
        keys += (1...3).map { ("Random\($0)_ModuleType", before.randomType($0), .random) }
        for (key, name, kind) in keys where contains(key) {
            guard let name, let value = after.archiveValue(forType: name, kind: kind, catalog: catalog) else { return nil }
            out.setDouble(key, value)
        }
        return out
    }
}

// MARK: - Analog oscillator waves

/// The Analog engine's oscillator waveforms (`Engine<n>_VA3Osc_Osc<k>Wave`). Pigments keeps them in the state but
/// doesn't publish them as plug-in parameters, so they change through a rebuild. Like the module types, the stored
/// number is `index / (items - 1)` in the list of the version that saved the preset (Pigments.xml `VAWave*`).
public enum PigmentsAnalogWave {
    public static func names(version: [Int]?, catalog: PigmentsCatalog? = nil) -> [String] {
        PigmentsCatalog.items(catalog?.enumVersions["analogWaves"] ?? PigmentsCatalog.bundledHistory["analogWaves"], version: version)
    }

    public static func key(engine: Int, osc: Int) -> String { "Engine\(engine)_VA3Osc_Osc\(osc)Wave" }

    /// The wave `archive` holds for oscillator `osc` (Pigments' default, the third item, when the key is missing).
    public static func name(in archive: PigmentsArchive, engine: Int, osc: Int, catalog: PigmentsCatalog? = nil) -> String? {
        let list = names(version: archive.versionNumbers, catalog: catalog)
        let index = archive.double(key(engine: engine, osc: osc)).map { Int(($0 * Double(list.count - 1)).rounded()) } ?? 2
        return list.indices.contains(index) ? list[index] : nil
    }

    /// The number to store for `name` in an archive saved by `version`; nil when that version has no such wave (Ramp
    /// needs a preset from Pigments 2.8 or later).
    public static func value(for name: String, version: [Int]?, catalog: PigmentsCatalog? = nil) -> Double? {
        let list = names(version: version, catalog: catalog)
        guard let index = list.firstIndex(of: name) else { return nil }
        return Double(Float(index) / Float(list.count - 1))
    }

}
