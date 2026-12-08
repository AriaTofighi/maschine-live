import Foundation
import PigmentsKit

// Pigments sound design on the host side: compiled scratch loads, the user-patch source of the browser, the index cache,
// init templates, wavetable names and bulk exports. The browser/preview half lives in PigmentsLibrary.swift.

enum PigmentsLibraryError: Error, CustomStringConvertible {
    case noCatalog
    case noTemplate
    case badArchive(String)
    case noState(String)
    case writeFailed(String)

    var description: String {
        switch self {
        case .noCatalog: return "Pigments catalog not found"
        case .noTemplate: return "Pigments Rack template not found"
        case .badArchive(let why): return "Not a Pigments state: \(why)"
        case .noState(let what): return "No state found in \(what)"
        case .writeFailed(let why): return "Could not write Rack: \(why)"
        }
    }
}

/// Sidecar JSON next to a saved patch: `<Name>.json` beside `<Name>.adg`.
struct PigmentsPatchSidecar: Codable, Equatable {
    var name: String
    var types: [String]
    var characters: [String]
    var macroNames: [String]
    var id: String
    var bank: String
    var author: String

    init(name: String, types: [String] = [], characters: [String] = [], macroNames: [String] = [], id: String = "",
         bank: String = "User", author: String = "") {
        self.name = name
        self.types = types
        self.characters = characters
        self.macroNames = macroNames
        self.id = id
        self.bank = bank
        self.author = author
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        name = try c.decode(String.self, forKey: .name)
        types = try c.decodeIfPresent([String].self, forKey: .types) ?? []
        characters = try c.decodeIfPresent([String].self, forKey: .characters) ?? []
        macroNames = try c.decodeIfPresent([String].self, forKey: .macroNames) ?? []
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        bank = try c.decodeIfPresent(String.self, forKey: .bank) ?? "User"
        author = try c.decodeIfPresent(String.self, forKey: .author) ?? ""
    }
}

/// One file's name and modification time; the index cache is valid while the lists of these are unchanged.
struct PigmentsIndexStamp: Codable, Equatable {
    let name: String
    let mtime: Double
}

struct PigmentsIndexResult {
    var factory: [PigmentsPreset]
    var user: [PigmentsPreset]
    var factoryRescanned: Bool
    var userRescanned: Bool
}

private struct PigmentsIndexCache: Codable {
    var version: Int
    var factoryRoot: String
    var factoryStamps: [PigmentsIndexStamp]
    var factory: [PigmentsPreset]
    var userRoot: String
    var userStamps: [PigmentsIndexStamp]
    var user: [PigmentsPreset]
}

extension PigmentsLibrary {
    /// Version 3 includes the processor-state hash for each factory preset.
    static let indexVersion = 3
    static let rackFolder = ["Presets", "Instruments", "MK3Live Pigments"]

    // MARK: - Version gate

    /// Structural edits (engine/filter/FX type, mod routes) rewrite the plug-in state with a catalog that is only valid for
    /// the Pigments version it was generated from.
    var structuralEditsAllowed: Bool {
        guard let catalog, let installed = installedVersion else { return false }
        return installed == catalog.pigmentsVersion
    }

    static func readInstalledVersion(_ plists: [URL]) -> String? {
        for url in plists {
            guard let data = try? Data(contentsOf: url),
                  let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
            else { continue }
            if let v = plist["CFBundleVersion"] as? String ?? plist["CFBundleShortVersionString"] as? String, !v.isEmpty { return v }
        }
        return nil
    }

    // MARK: - State store

    func makeStore() -> PigmentsStateStore {
        let store = PigmentsStateStore(directory: storeDirectory)
        store.nksResolver = { [weak self] id in self?.readyNKSIndex()?[id] }
        return store
    }

    var stateIndexReady: Bool { readyNKSIndex() != nil }

    func readyNKSIndex() -> [String: URL]? {
        nksLock.lock()
        defer { nksLock.unlock() }
        return nksIndexCache
    }

    func publishFactoryIndex(_ presets: [PigmentsPreset]) {
        var index = [String: URL]()
        for preset in presets {
            if let id = preset.id, index[id] == nil { index[id] = URL(fileURLWithPath: preset.nksfPath) }
        }
        nksLock.lock()
        nksIndexCache = index
        nksLock.unlock()
        onStateIndexReady?()
    }

    /// Reads the preset index in the background at launch, so Save and Make editable don't scan it on the main thread.
    func prewarmIndex() {
        _ = store
        let nksDir = self.nksDir, cacheFile = self.cacheFile, userDir = Self.userDirectory(libraryRoot: libraryRoot)
        ioQueue.async { [weak self] in
            let index = Self.loadIndex(nksDir: nksDir, userDir: userDir, cacheFile: cacheFile)
            DispatchQueue.main.async {
                self?.prewarmedIndex = (index.factory, index.user)
                self?.publishFactoryIndex(index.factory)
            }
        }
    }

    /// The factory and user presets without touching the browser: loaded, prewarmed, or (rarely) read now.
    private func indexForLookup() -> (factory: [PigmentsPreset], user: [PigmentsPreset]) {
        if loaded { return (factoryPresets, userPresets) }
        if let prewarmedIndex { return prewarmedIndex }
        let index = Self.loadIndex(nksDir: nksDir, userDir: Self.userDirectory(libraryRoot: libraryRoot), cacheFile: cacheFile)
        prewarmedIndex = (index.factory, index.user)
        return (index.factory, index.user)
    }

    func loadTemplate() throws -> ADGWriter.Template {
        stateLock.lock()
        defer { stateLock.unlock() }
        if let templateCache { return templateCache }
        guard let url = templateOverride ?? PigmentsExporter.defaultTemplateURL(), let data = try? Data(contentsOf: url) else {
            throw PigmentsLibraryError.noTemplate
        }
        let template = try ADGWriter.Template(gzipped: data)
        templateCache = template
        return template
    }

    // MARK: - Compiled Racks

    func compileRack(archive: Data, boost: Set<String> = [], catalog: PigmentsCatalog, template: ADGWriter.Template) throws -> PigmentsExporter.CompiledRack {
        let rack = try PigmentsExporter.compileRack(archive: archive, boost: boost, catalog: catalog, template: template)
        store.save(archive)
        store.saveWindow(rack.window, boost: boost, id: rack.id)
        return rack
    }

    static func scratchURL(libraryRoot: URL, slotB: Bool) -> (parts: [String], url: URL) {
        let parts = rackFolder + ["_Scratch", slotB ? "MK3 Pigments B.adg" : "MK3 Pigments A.adg"]
        return (parts, parts.reduce(libraryRoot) { $0.appendingPathComponent($1) })
    }

    /// Compile a window for `archive`, save the state, and write the next scratch slot (A and B alternate so Live has
    /// already indexed both). Completion runs on the main queue.
    func writeScratch(archive: Data, libraryRoot: URL, boost: Set<String>,
                      completion: @escaping (Result<(parts: [String], id: String, window: PigmentsWindow), Error>) -> Void) {
        let catalog = self.catalog
        _ = store   // created on the caller's thread
        scratchQueue.async {
            let result: Result<(parts: [String], id: String, window: PigmentsWindow), Error>
            do {
                guard let catalog else { throw PigmentsLibraryError.noCatalog }
                let compiled = try self.compileRack(archive: archive, boost: boost, catalog: catalog, template: try self.loadTemplate())
                let slot = Self.scratchURL(libraryRoot: libraryRoot, slotB: self.scratchUsesB)
                do {
                    try FileManager.default.createDirectory(at: slot.url.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try compiled.data.write(to: slot.url, options: .atomic)
                } catch { throw PigmentsLibraryError.writeFailed(error.localizedDescription) }
                self.scratchUsesB.toggle()
                result = .success((slot.parts, compiled.id, compiled.window))
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async { completion(result) }
        }
    }

    // MARK: - Archives

    /// The state archive of a factory NKSF preset or a saved user patch (the `ProcessorState` of its `.adg`).
    func archive(for preset: PigmentsPreset) throws -> Data {
        if let adgPath = preset.adgPath { return try ADGWriter.archive(fromADG: URL(fileURLWithPath: adgPath)) }
        if let engine = Self.initEngineType(preset) {
            guard let data = initArchive(engineType: engine) else { throw PigmentsLibraryError.badArchive("no Init for \(engine)") }
            return data
        }
        do { return try NKSFFile(url: URL(fileURLWithPath: preset.nksfPath)).archiveData } catch { throw PigmentsLibraryError.badArchive("\(error)") }
    }

    // MARK: - Lookup

    /// The preset a Rack of that name was exported from. Live names a loaded Rack after its file, which is
    /// `safeName(preset.name)`; saved user patches win over factory presets of the same name.
    func preset(matchingRackName name: String) -> PigmentsPreset? {
        let key = Self.rackKey(name)
        if let map = presetsByRackName { return map[key] }
        if loaded {
            let map = Self.rackMap(allPresets)
            presetsByRackName = map
            return map[key]
        }
        // Index not loaded yet: the prewarmed copy, without touching the browser state.
        let index = indexForLookup()
        return Self.rackMap(index.factory + index.user)[key]
    }

    static func rackKey(_ name: String) -> String { PigmentsExporter.safeName(name).lowercased() }

    static func rackMap(_ presets: [PigmentsPreset]) -> [String: PigmentsPreset] {
        var map = [String: PigmentsPreset]()
        for p in presets where p.adgPath == nil { map[rackKey(p.name)] = map[rackKey(p.name)] ?? p }
        for p in presets where p.adgPath != nil { map[rackKey(p.name)] = p }
        return map
    }

    // MARK: - Init templates

    /// How each engine type's Init is derived. Pigments ships no preset named Init: its one `Default` (Arturia, Pigments
    /// 1.90, Wavetable engine 1, engine 2 bypassed, MultiMode filter, Delay + Reverb + Aux Reverb, no routes) is the
    /// closest thing. Sample starts from `Granular Pad`, the same skeleton with the Sample engine and a sample loaded.
    /// Every Init is re-stamped as saved by the catalog's Pigments version (see `PigmentsArchive.restamped`): a 1.90
    /// archive could not hold Harmonic, Modal or any later filter/FX type, which would lock them out of the Structure
    /// menu. Keys Default lacks stay missing, so Pigments gives them their defaults, as when it loads an old preset.
    struct InitRecipe: Equatable {
        let basePreset: String
        let setEngineType: Bool
        let stripRoutes: Bool
    }

    static let initRecipes: [String: InitRecipe] = [
        "Wavetable": InitRecipe(basePreset: "Default", setEngineType: false, stripRoutes: true),
        "Analog": InitRecipe(basePreset: "Default", setEngineType: true, stripRoutes: true),
        "Sample": InitRecipe(basePreset: "Granular Pad", setEngineType: false, stripRoutes: true),
        "Harmonic": InitRecipe(basePreset: "Default", setEngineType: true, stripRoutes: true),
        "Modal": InitRecipe(basePreset: "Default", setEngineType: true, stripRoutes: true)
    ]

    static let initPathPrefix = "init:"
    static let initEngineOrder = ["Analog", "Wavetable", "Sample", "Harmonic", "Modal"]

    /// Browser entries for the Init templates: "Init Analog" … "Init Modal", bank and type "Init". Their `nksfPath` is
    /// `init:<engine>` (a key for favorites and Recent, not a file); `archive(for:)` builds the state. Only engines whose
    /// base preset is installed are listed, and none without a catalog.
    func initPresets() -> [PigmentsPreset] {
        guard catalog != nil else { return [] }
        let names = Set(factoryPresets.map(\.name))
        return Self.initEngineOrder.compactMap { engine in
            guard let recipe = Self.initRecipes[engine], names.contains(recipe.basePreset) else { return nil }
            return PigmentsPreset(name: "Init \(engine)", author: "MK3Live", bank: "Init", types: ["Init"], characters: [],
                                  comment: "A plain \(engine) patch to build from", nksfPath: Self.initPathPrefix + engine,
                                  previewPath: nil, macroNames: ["Macro 1", "Macro 2", "Macro 3", "Macro 4"])
        }
    }

    static func initEngineType(_ preset: PigmentsPreset) -> String? {
        guard preset.adgPath == nil, preset.nksfPath.hasPrefix(initPathPrefix) else { return nil }
        return String(preset.nksfPath.dropFirst(initPathPrefix.count))
    }

    /// The factory preset the Init of `engineType` starts from (see `initRecipes`). It is not itself the Init (old version
    /// stamp, and for Analog, Harmonic and Modal the wrong engine type): use `initArchive(engineType:)` for the real state.
    func initTemplate(engineType: String) -> PigmentsPreset? {
        guard let recipe = Self.initRecipes[engineType] else { return nil }
        let factory = indexForLookup().factory
        return factory.first { $0.name == recipe.basePreset }
    }

    /// A state archive whose engine 1 is `engineType` with nothing routed: the Init to start building from. Nil when the
    /// type is unknown, the base preset or catalog is missing, or the result does not verify.
    func initArchive(engineType: String) -> Data? {
        guard let recipe = Self.initRecipes[engineType], let catalog, let base = initTemplate(engineType: engineType),
              let data = try? archive(for: base), let old = try? PigmentsArchive(data: data),
              var archive = old.restamped(version: catalog.pigmentsVersion, catalog: catalog) else { return nil }
        let structure = PigmentsStructure(archive: archive, catalog: catalog)
        if recipe.setEngineType {
            guard let value = structure.archiveValue(forType: engineType, kind: .engine, catalog: catalog) else { return nil }
            archive.setDouble("Engine1_ModuleType", value)
        }
        if recipe.stripRoutes {
            for key in archive.keys(prefix: "Modulations_") { archive.remove(key: key) }
        }
        if archive.double("Engine1_Bypass") ?? 0 >= 0.5 { archive.setDouble("Engine1_Bypass", 0) }
        let result = archive.serialized()
        guard let check = try? PigmentsArchive(data: result) else { return nil }
        let final = PigmentsStructure(archive: check, catalog: catalog)
        guard final.engineType(1) == engineType, !final.engineBypassed(1) else { return nil }
        return result
    }

    // MARK: - Wavetables

    static let defaultWavetableDirectory = URL(fileURLWithPath: "/Library/Arturia/Pigments/resources/internal_presets/wt/Factory")
    static let defaultMiscWavetableDirectory = URL(fileURLWithPath: "/Library/Arturia/Samples/Pigments/Misc")
    /// Wavetables under `Samples/Pigments/Misc` that factory presets reference by name (the other Misc file, `Max Table`, is not
    /// used by any factory preset, so its name is unverified).
    static let knownMiscWavetables: Set<String> = ["Lanark", "MDN Hard FM", "Minor Bass", "Minor Bass 2", "Objeckt"]

    /// The strings `Engine1_WavetablePresetName` / `Engine2_WavetablePresetName` hold: the names (without extension) of the
    /// 119 factory `.wt` presets, plus the Misc wavetables factory presets use, sorted.
    func wavetableNames() -> [String] {
        stateLock.lock()
        if let wavetableCache { stateLock.unlock(); return wavetableCache }
        stateLock.unlock()
        let names = Self.wavetableNames(factoryDirectory: Self.defaultWavetableDirectory, miscDirectory: Self.defaultMiscWavetableDirectory)
        stateLock.lock()
        wavetableCache = names
        stateLock.unlock()
        return names
    }

    static func wavetableNames(factoryDirectory: URL, miscDirectory: URL) -> [String] {
        func stems(_ dir: URL, ext: String) -> [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? [])
                .filter { ($0 as NSString).pathExtension.lowercased() == ext }
                .map { ($0 as NSString).deletingPathExtension }
        }
        let names = Set(stems(factoryDirectory, ext: "wt")).union(stems(miscDirectory, ext: "wav").filter(knownMiscWavetables.contains))
        return names.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: - Samples

    /// Samples a Sample engine can load: every `.wav` under the factory sample folders (`Factory/…`, `Misc/…`), as paths
    /// relative to the sample root, the form the state stores (see `PigmentsSampleObject`).
    func samplePaths() -> [String] {
        stateLock.lock()
        if let sampleCache { stateLock.unlock(); return sampleCache }
        stateLock.unlock()
        let paths = Self.samplePaths(root: PigmentsSampleObject.sampleRoot)
        stateLock.lock()
        sampleCache = paths
        stateLock.unlock()
        return paths
    }

    static func samplePaths(root: URL) -> [String] {
        var out = [String]()
        for folder in ["Factory", "Misc"] {
            guard let walker = FileManager.default.enumerator(atPath: root.appendingPathComponent(folder).path) else { continue }
            for case let relative as String in walker where (relative as NSString).pathExtension.lowercased() == "wav" {
                let path = folder + "/" + relative
                if PigmentsSampleObject.blob(path: path) != nil { out.append(path) }
            }
        }
        return out.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    // MARK: - User patches

    static func userDirectory(libraryRoot: URL) -> URL {
        (rackFolder + ["User"]).reduce(libraryRoot) { $0.appendingPathComponent($1) }
    }

    /// Save as a user patch: `<User Library>/Presets/Instruments/MK3Live Pigments/User/<Name>.adg` + `<Name>.json`, then
    /// reindex so the browser shows it (bank "User"). Returns the User Library path segments of the `.adg`.
    func saveUserPatch(name: String, archive: Data, macroNames: [String], types: [String], boost: Set<String> = [],
                       libraryRoot: URL) throws -> [String] {
        guard let catalog else { throw PigmentsLibraryError.noCatalog }
        let compiled = try compileRack(archive: archive, boost: boost, catalog: catalog, template: try loadTemplate())
        let base = PigmentsExporter.safeName(name)
        let dir = Self.userDirectory(libraryRoot: libraryRoot)
        let adgURL = dir.appendingPathComponent(base + ".adg")
        let sidecar = PigmentsPatchSidecar(name: name.trimmingCharacters(in: .whitespacesAndNewlines), types: types,
                                           macroNames: macroNames.isEmpty ? compiled.structure.macroNames : macroNames, id: compiled.id)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try compiled.data.write(to: adgURL, options: .atomic)
            try encoder.encode(sidecar).write(to: dir.appendingPathComponent(base + ".json"), options: .atomic)
        } catch { throw PigmentsLibraryError.writeFailed(error.localizedDescription) }
        self.libraryRoot = libraryRoot
        userPresets = Self.scanUser(userDir: dir)
        if let warm = prewarmedIndex { prewarmedIndex = (warm.factory, userPresets) }
        if loaded {
            applyIndex()
            refilter(resetIndex: false, preview: false)    // saving from the Device page mustn't audition a preset
            onChange?()
        }
        let nksDir = self.nksDir, cacheFile = self.cacheFile
        ioQueue.async { _ = Self.loadIndex(nksDir: nksDir, userDir: dir, cacheFile: cacheFile) }
        return Self.rackFolder + ["User", base + ".adg"]
    }

    // MARK: - Index

    private static func mtime(_ url: URL) -> Double {
        ((try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast).timeIntervalSince1970
    }

    static func factoryFiles(nksDir: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: nksDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.pathExtension.lowercased() == "nksf" }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    }

    static func factoryStamps(_ files: [URL], nksDir: URL) -> [PigmentsIndexStamp] {
        var stamps = files.map { PigmentsIndexStamp(name: $0.lastPathComponent, mtime: mtime($0)) }
        // The previews folder gains files after the NKSFs are scanned.
        let previews = nksDir.appendingPathComponent(".previews")
        if FileManager.default.fileExists(atPath: previews.path) { stamps.append(PigmentsIndexStamp(name: ".previews", mtime: mtime(previews))) }
        return stamps
    }

    static func userStamps(userDir: URL) -> [PigmentsIndexStamp] {
        ((try? FileManager.default.contentsOfDirectory(at: userDir, includingPropertiesForKeys: nil)) ?? [])
            .filter { ["adg", "json"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { PigmentsIndexStamp(name: $0.lastPathComponent, mtime: mtime($0)) }
    }

    /// User patches: every `<Name>.json` sidecar that has a `<Name>.adg` next to it.
    static func scanUser(userDir: URL) -> [PigmentsPreset] {
        let files = (try? FileManager.default.contentsOfDirectory(at: userDir, includingPropertiesForKeys: nil)) ?? []
        var presets = [PigmentsPreset]()
        for json in files where json.pathExtension.lowercased() == "json" {
            let adg = json.deletingPathExtension().appendingPathExtension("adg")
            guard FileManager.default.fileExists(atPath: adg.path), let data = try? Data(contentsOf: json),
                  let side = try? JSONDecoder().decode(PigmentsPatchSidecar.self, from: data) else { continue }
            let macros = (side.macroNames + ["Macro 1", "Macro 2", "Macro 3", "Macro 4"].dropFirst(side.macroNames.count)).prefix(4)
            presets.append(PigmentsPreset(name: side.name, author: side.author, bank: side.bank.isEmpty ? "User" : side.bank,
                                          types: side.types, characters: side.characters, comment: "", nksfPath: adg.path,
                                          previewPath: nil, macroNames: Array(macros), adgPath: adg.path))
        }
        return presets.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    /// Factory presets from the cache while the NKSF names + modification times match, else a rescan; user patches likewise.
    static func loadIndex(nksDir: URL, userDir: URL, cacheFile: URL) -> PigmentsIndexResult {
        let files = factoryFiles(nksDir: nksDir)
        let fStamps = factoryStamps(files, nksDir: nksDir)
        let uStamps = userStamps(userDir: userDir)
        let cached = (try? Data(contentsOf: cacheFile)).flatMap { try? JSONDecoder().decode(PigmentsIndexCache.self, from: $0) }
        let cacheOK = cached?.version == indexVersion
        var result = PigmentsIndexResult(factory: [], user: [], factoryRescanned: false, userRescanned: false)
        if let cached, cacheOK, cached.factoryRoot == nksDir.path, cached.factoryStamps == fStamps {
            result.factory = cached.factory
        } else {
            let previews = nksDir.appendingPathComponent(".previews")
            result.factory = files.compactMap { parseNKSF(url: $0, previewsDir: previews) }
            result.factoryRescanned = true
        }
        if let cached, cacheOK, cached.userRoot == userDir.path, cached.userStamps == uStamps {
            result.user = cached.user
        } else {
            result.user = scanUser(userDir: userDir)
            result.userRescanned = true
        }
        if result.factoryRescanned || result.userRescanned {
            let cache = PigmentsIndexCache(version: indexVersion, factoryRoot: nksDir.path, factoryStamps: fStamps, factory: result.factory,
                                           userRoot: userDir.path, userStamps: uStamps, user: result.user)
            try? FileManager.default.createDirectory(at: cacheFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(cache) { try? data.write(to: cacheFile, options: .atomic) }
        }
        return result
    }

    // MARK: - Bulk export

    /// Rewrites every factory preset as a compiled Rack in `<libraryRoot>/Presets/Instruments/MK3Live Pigments/<Type>/<Name>.adg`
    /// (replacing old 61-parameter exports, which carry no state id). `progress` and `completion` (racks written) run on main.
    func regenerateExports(libraryRoot: URL, progress: @escaping (Int, Int) -> Void, completion: @escaping (Int) -> Void) {
        let catalog = self.catalog
        let nksDir = self.nksDir, store = self.store
        DispatchQueue.global(qos: .userInitiated).async {
            guard let catalog, let template = try? self.loadTemplate() else {
                DispatchQueue.main.async { completion(0) }
                return
            }
            let files = Self.factoryFiles(nksDir: nksDir)
            let failures = PigmentsExporter.export(files: files, library: libraryRoot, catalog: catalog, template: template,
                                                    force: true, store: store) { done, total in
                DispatchQueue.main.async { progress(done, total) }
            }
            DispatchQueue.main.async { completion(files.count - failures.count) }
        }
    }
}
