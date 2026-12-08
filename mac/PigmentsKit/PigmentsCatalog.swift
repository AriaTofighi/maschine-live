import Foundation

/// One Pigments VST3/AU parameter from `catalog.json`.
public struct CatalogParam: Codable, Equatable, Hashable {
    public struct Requirement: Codable, Equatable, Hashable {
        /// `engine1 engine2 filter1 filter2 fxA1 ... fxAux3`; nil when the parameter always matters.
        public var slot: String?
        public var types: [String]?
    }

    public static func isMacro(_ name: String) -> Bool {
        ["Macro 1", "Macro 2", "Macro 3", "Macro 4"].contains(name)
    }

    public var id: Int
    public var name: String
    public var key: String?
    public var writable: Bool
    public var section: String?
    public var subpage: String?
    public var order: Int?
    public var priority: Int?
    public var requires: Requirement?

    public init(id: Int, name: String, key: String? = nil, writable: Bool = true, section: String? = nil, subpage: String? = nil,
                order: Int? = nil, priority: Int? = nil, requires: Requirement? = nil) {
        self.id = id
        self.name = name
        self.key = key
        self.writable = writable
        self.section = section
        self.subpage = subpage
        self.order = order
        self.priority = priority
        self.requires = requires
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        writable = try c.decodeIfPresent(Bool.self, forKey: .writable) ?? true
        section = try c.decodeIfPresent(String.self, forKey: .section)
        subpage = try c.decodeIfPresent(String.self, forKey: .subpage)
        order = try c.decodeIfPresent(Int.self, forKey: .order)
        priority = try c.decodeIfPresent(Int.self, forKey: .priority)
        requires = try c.decodeIfPresent(Requirement.self, forKey: .requires)
    }
}

/// The checked-in description of every Pigments parameter (see `mac/PigmentsKit/Resources/catalog.json`).
public struct PigmentsCatalog: Decodable {
    public struct Section: Codable, Equatable, Hashable {
        public var id: String
        public var title: String
        public var group: String
        public init(id: String, title: String, group: String) {
            self.id = id
            self.title = title
            self.group = group
        }
    }

    public struct EnumValue: Codable, Equatable, Hashable {
        public var name: String
        public var value: Double
    }

    public struct Enums: Codable, Equatable {
        public var engineTypes: [EnumValue]
        public var filterTypes: [EnumValue]
        public var fxTypes: [EnumValue]
        /// Random 1–3 module types (Turing, Sample & Hold, Binary, Random, Voice Modulator). Optional in older catalogs.
        public var randomTypes: [EnumValue]?
    }

    public struct ModSource: Codable, Equatable, Hashable {
        public var token: String
        public var label: String
        public var color: String?
    }

    public struct ModDestination: Codable, Equatable, Hashable {
        public var token: String
        public var label: String
        public var paramId: Int?
        /// For FX `FX<k> Mod<N>` destinations: the parameter they drive for each FX type of the slot.
        public var paramIdByType: [String: Int]?
    }

    public enum CatalogError: Error, CustomStringConvertible {
        case notFound
        public var description: String { "Pigments catalog.json not found" }
    }

    public let pigmentsVersion: String
    public let sections: [Section]
    public let enums: Enums
    public let modSources: [ModSource]
    public let modDestinations: [ModDestination]
    public let params: [CatalogParam]

    struct EnumEra: Decodable {
        let since: String
        let items: [String]
    }
    private struct History: Decodable { let enumVersions: [String: [EnumEra]] }
    // Catalogs from before the version tables were included use the shipped tables.
    static let bundledHistory: [String: [EnumEra]] = {
        for url in candidateURLs() {
            if let data = try? Data(contentsOf: url), let history = try? JSONDecoder().decode(History.self, from: data) {
                return history.enumVersions
            }
        }
        return [:]
    }()
    let enumVersions: [String: [EnumEra]]
    static func items(_ eras: [EnumEra]?, version: [Int]?) -> [String] {
        guard let version else { return eras?.last?.items ?? [] }
        let saved = Array((version + [0, 0, 0]).prefix(3))
        return eras?.last { era in
            let since = era.since.split(separator: ".").compactMap { Int($0) }
            return !saved.lexicographicallyPrecedes(since)
        }?.items ?? eras?.first?.items ?? []
    }
    public let destinationsByParamId: [Int: [String]]
    public let sourceByToken: [String: ModSource]
    public let destinationByToken: [String: ModDestination]

    private let paramsById: [Int: CatalogParam]
    private let sectionIndexById: [String: Int]
    private let subpageIndexByParam: [Int: Int]

    private enum CodingKeys: String, CodingKey { case pigmentsVersion, sections, enums, enumVersions, modSources, modDestinations, params }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pigmentsVersion = try c.decodeIfPresent(String.self, forKey: .pigmentsVersion) ?? ""
        sections = try c.decode([Section].self, forKey: .sections)
        enums = try c.decode(Enums.self, forKey: .enums)
        modSources = try c.decodeIfPresent([ModSource].self, forKey: .modSources) ?? []
        modDestinations = try c.decodeIfPresent([ModDestination].self, forKey: .modDestinations) ?? []
        enumVersions = try c.decodeIfPresent([String: [EnumEra]].self, forKey: .enumVersions) ?? Self.bundledHistory
        sourceByToken = Dictionary(modSources.map { ($0.token, $0) }, uniquingKeysWith: { first, _ in first })
        destinationByToken = Dictionary(modDestinations.map { ($0.token, $0) }, uniquingKeysWith: { first, _ in first })
        var destinations = [Int: [String]]()
        for dest in modDestinations {
            var ids = Set(dest.paramIdByType?.map(\.value) ?? [])
            if let id = dest.paramId { ids.insert(id) }
            for id in ids { destinations[id, default: []].append(dest.token) }
        }
        destinationsByParamId = destinations
        params = try c.decode([CatalogParam].self, forKey: .params)
        var byId = [Int: CatalogParam]()
        for p in params where byId[p.id] == nil { byId[p.id] = p }
        paramsById = byId
        sectionIndexById = Dictionary(uniqueKeysWithValues: sections.enumerated().map { ($1.id, $0) })
        // Sub-page order = first appearance of its title within the section, in catalog order.
        var seen = [String: [String]]()
        var index = [Int: Int]()
        for p in params {
            guard let section = p.section, let sub = p.subpage else { continue }
            var titles = seen[section] ?? []
            if let i = titles.firstIndex(of: sub) {
                index[p.id] = i
            } else {
                titles.append(sub)
                index[p.id] = titles.count - 1
            }
            seen[section] = titles
        }
        subpageIndexByParam = index
    }

    public init(data: Data) throws {
        self = try JSONDecoder().decode(PigmentsCatalog.self, from: data)
    }

    public init(url: URL) throws {
        try self.init(data: Data(contentsOf: url))
    }

    public func param(id: Int) -> CatalogParam? { paramsById[id] }
    public func sectionIndex(_ id: String) -> Int { sectionIndexById[id] ?? Int.max }
    public func section(_ id: String) -> Section? { sectionIndexById[id].map { sections[$0] } }
    func subpageIndex(of param: CatalogParam) -> Int { subpageIndexByParam[param.id] ?? 0 }

    /// Where the catalog lives at run time: `PigmentsCatalog.json` in the app bundle's resources, `$PIGMENTS_CATALOG`,
    /// or `mac/PigmentsKit/Resources/catalog.json` found by walking up from the executable and the working directory.
    public static func bundled() -> PigmentsCatalog? {
        for url in candidateURLs() where FileManager.default.fileExists(atPath: url.path) {
            if let catalog = try? PigmentsCatalog(url: url) { return catalog }
        }
        return nil
    }

    static func candidateURLs() -> [URL] {
        var urls = [URL]()
        if let env = ProcessInfo.processInfo.environment["PIGMENTS_CATALOG"], !env.isEmpty { urls.append(URL(fileURLWithPath: env)) }
        if let url = Bundle.main.url(forResource: "PigmentsCatalog", withExtension: "json") { urls.append(url) }
        let repoPath = "mac/PigmentsKit/Resources/catalog.json"
        var starts = [URL]()
        if let exe = Bundle.main.executableURL { starts.append(exe.resolvingSymlinksInPath()) }
        starts.append(URL(fileURLWithPath: CommandLine.arguments.first ?? "").resolvingSymlinksInPath())
        starts.append(URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true))
        for start in starts {
            // Executables start from their folder; the working directory starts from itself.
            var dir = start.hasDirectoryPath ? start : start.deletingLastPathComponent()
            for _ in 0..<10 {
                urls.append(dir.appendingPathComponent(repoPath))
                let parent = dir.deletingLastPathComponent()
                if parent == dir { break }
                dir = parent
            }
        }
        var seen = Set<String>()
        return urls.filter { seen.insert($0.path).inserted }
    }
}
