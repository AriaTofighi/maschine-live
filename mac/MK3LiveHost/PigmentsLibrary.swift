import AVFoundation
import Foundation
import PanelKit
import PigmentsKit

/// One Arturia Pigments preset parsed from its NKSF metadata + audio preview.
public struct PigmentsPreset: Codable, Equatable {
    public let name: String
    public let author: String
    public let bank: String
    public let types: [String]
    public let characters: [String]
    public let comment: String
    public let nksfPath: String
    public let previewPath: String?
    public let macroNames: [String]
    /// A saved user patch: the `.adg` it lives in (nil for factory NKSF presets). User patches also use it as `nksfPath`,
    /// so favorites and the recent list keep one key per preset.
    public var id: String? = nil
    public var adgPath: String? = nil

    public var primaryType: String { types.first ?? "Unsorted" }
}

/// Fast local index, tag filter, native Ogg Vorbis audio previewer, and Live .adg generator for Arturia Pigments.
final class PigmentsLibrary {
    static let defaultNKSDir = URL(fileURLWithPath: "/Library/Arturia/Pigments/Third Party/Native Instruments/presets")
    static let cacheURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MK3Live/pigments-index.json")

    static let marksURL = cacheURL.deletingLastPathComponent().appendingPathComponent("pigments-favorites.json")

    /// Which presets the list shows before the type, character and bank filters.
    enum Collection: String, CaseIterable { case all = "All presets", favorites = "Favorites", recent = "Recent" }

    private struct Marks: Codable {
        var favorites: [String]
        var recent: [String]
    }

    private(set) var collection = Collection.all
    private(set) var favorites = Set<String>()
    private(set) var recent = [String]()
    private let marksURL: URL
    /// Where the factory NKSF presets live.
    let nksDir: URL
    let cacheFile: URL
    /// The Ableton User Library the saved user patches are indexed from (and, by default, exports go to).
    var libraryRoot: URL
    let storeDirectory: URL
    let templateOverride: URL?
    let catalogOverride: URL?
    let versionPlists: [URL]

    static let defaultLibraryRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Music/Ableton/User Library")
    static let defaultVersionPlists = [URL(fileURLWithPath: "/Library/Audio/Plug-Ins/VST3/Pigments.vst3/Contents/Info.plist"),
                                       URL(fileURLWithPath: "/Library/Audio/Plug-Ins/Components/Pigments.component/Contents/Info.plist")]

    init(marksURL: URL = PigmentsLibrary.marksURL, nksDir: URL = PigmentsLibrary.defaultNKSDir,
         cacheFile: URL = PigmentsLibrary.cacheURL, libraryRoot: URL = PigmentsLibrary.defaultLibraryRoot,
         storeDirectory: URL = PigmentsStateStore.defaultDirectory, templateURL: URL? = nil, catalogURL: URL? = nil,
         versionPlists: [URL] = PigmentsLibrary.defaultVersionPlists) {
        self.marksURL = marksURL
        self.nksDir = nksDir
        self.cacheFile = cacheFile
        self.libraryRoot = libraryRoot
        self.storeDirectory = storeDirectory
        templateOverride = templateURL
        catalogOverride = catalogURL
        self.versionPlists = versionPlists
        if let data = try? Data(contentsOf: marksURL), let marks = try? JSONDecoder().decode(Marks.self, from: data) {
            favorites = Set(marks.favorites)
            recent = marks.recent
        }
    }

    private func saveMarks() {
        let marks = Marks(favorites: favorites.sorted(), recent: recent)
        let url = marksURL
        ioQueue.async {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(marks) { try? data.write(to: url, options: .atomic) }
        }
    }

    func isFavorite(_ preset: PigmentsPreset) -> Bool { favorites.contains(preset.nksfPath) }

    /// SHIFT + D5: star or unstar the selected preset.
    func toggleFavorite() {
        guard let preset = currentPreset else { return }
        if favorites.remove(preset.nksfPath) == nil {
            favorites.insert(preset.nksfPath)
            status = "★ Added \(preset.name) to favorites"
        } else {
            status = "Removed \(preset.name) from favorites"
        }
        saveMarks()
        if collection == .favorites { refilter(resetIndex: false) }
        onChange?()
    }

    /// SHIFT + D6: All presets → Favorites → Recent.
    func cycleCollection() {
        let all = Collection.allCases
        collection = all[(all.firstIndex(of: collection)! + 1) % all.count]
        status = collection.rawValue
        refilter(resetIndex: true)
        onChange?()
    }

    /// Remember a preset loaded into Live, newest first.
    func markLoaded(_ preset: PigmentsPreset) {
        recent.removeAll { $0 == preset.nksfPath }
        recent.insert(preset.nksfPath, at: 0)
        recent = Array(recent.prefix(50))
        saveMarks()
    }

    /// Serializes scratch writes so A and B alternate.
    let scratchQueue = DispatchQueue(label: "mk3live.pigments-scratch", qos: .userInitiated)
    let ioQueue = DispatchQueue(label: "mk3live.pigments-io", qos: .utility)
    private(set) var allPresets = [PigmentsPreset]()
    var factoryPresets = [PigmentsPreset]()
    var userPresets = [PigmentsPreset]()
    var presetsByRackName: [String: PigmentsPreset]?

    // Pigments sound design (see PigmentsPatches.swift)
    /// `PigmentsCatalog.bundled()`, read once.
    lazy var catalog: PigmentsCatalog? = catalogOverride.flatMap { try? PigmentsCatalog(url: $0) } ?? PigmentsCatalog.bundled()
    /// Version of the installed Pigments plug-in (its VST3 `CFBundleVersion`), nil when it is not installed.
    lazy var installedVersion: String? = Self.readInstalledVersion(versionPlists)
    /// Saved state archives by id; factory ids resolve through a lazily built, background NKS index.
    lazy var store: PigmentsStateStore = makeStore()
    let stateLock = NSLock()
    /// Guards `nksIndexCache` alone, so the long first build never holds `stateLock`.
    let nksLock = NSLock()
    var nksIndexCache: [String: URL]?
    /// Called on the main queue once the factory id index is built.
    var onStateIndexReady: (() -> Void)?
    /// The preset index read in the background at launch, for lookups before the Browser has loaded it.
    var prewarmedIndex: (factory: [PigmentsPreset], user: [PigmentsPreset])?
    var templateCache: ADGWriter.Template?
    /// Which scratch slot the next `writeScratch` uses (guarded by `scratchQueue`).
    var scratchUsesB = false
    var wavetableCache: [String]?
    var sampleCache: [String]?
    private(set) var availableTypes = [String]()
    private(set) var availableCharacters = [String]()
    private(set) var availableBanks = [String]()
    private(set) var loading = false
    private(set) var loaded = false

    // Active browser filter/selection state (main thread)
    private(set) var selectedType: String?
    private(set) var selectedCharacter: String?
    private(set) var selectedBank: String?
    private(set) var filtered = [PigmentsPreset]()
    private(set) var index = 0
    var autoPreview = true
    var status = ""

    private let player = PreviewPlayer()
    private var previewTimer: Timer?
    var onChange: (() -> Void)?
    var onPreviewFile: ((String?) -> Void)?

    var isAvailable: Bool {
        FileManager.default.fileExists(atPath: nksDir.path)
    }

    var currentPreset: PigmentsPreset? {
        filtered.indices.contains(index) ? filtered[index] : nil
    }

    func loadIfNeeded() {
        guard !loaded && !loading else { return }
        loading = true
        let nksDir = self.nksDir
        let cacheFile = self.cacheFile
        let userDir = Self.userDirectory(libraryRoot: libraryRoot)
        ioQueue.async {
            let index = Self.loadIndex(nksDir: nksDir, userDir: userDir, cacheFile: cacheFile)
            DispatchQueue.main.async {
                self.publishFactoryIndex(index.factory)
                self.factoryPresets = index.factory
                self.userPresets = index.user
                self.applyIndex()
                self.loading = false
                self.loaded = true
                self.refilter(resetIndex: true)
                self.onChange?()
            }
        }
    }

    /// Merges the Init templates (bank and type "Init", first: where a new sound starts), the factory presets and the user
    /// patches (last, bank "User"), and refreshes the filter choices.
    func applyIndex() {
        allPresets = initPresets() + factoryPresets + userPresets
        availableTypes = Array(Set(allPresets.flatMap(\.types))).sorted()
        availableCharacters = Array(Set(allPresets.flatMap(\.characters))).sorted()
        availableBanks = Array(Set(allPresets.map(\.bank).filter { !$0.isEmpty })).sorted()
        presetsByRackName = nil
    }

    func refilter(resetIndex: Bool, preview: Bool = true) {
        let source: [PigmentsPreset]
        switch collection {
        case .all: source = allPresets
        case .favorites: source = allPresets.filter { favorites.contains($0.nksfPath) }
        case .recent:
            let byPath = Dictionary(allPresets.map { ($0.nksfPath, $0) }, uniquingKeysWith: { a, _ in a })
            source = recent.compactMap { byPath[$0] }
        }
        filtered = source.filter { p in
            if let t = selectedType, !p.types.contains(t) { return false }
            if let c = selectedCharacter, !p.characters.contains(c) { return false }
            if let b = selectedBank, p.bank != b { return false }
            return true
        }
        if resetIndex { index = 0 }
        else { index = min(index, max(0, filtered.count - 1)) }
        if preview { schedulePreview() }
    }

    func step(_ delta: Int) {
        guard !filtered.isEmpty else { return }
        let next = max(0, min(filtered.count - 1, index + delta))
        guard next != index else { return }
        index = next
        status = ""
        schedulePreview()
        onChange?()
    }

    func cycleType(_ delta: Int = 1) {
        selectedType = Self.cycleOptional(selectedType, in: availableTypes, delta: delta)
        status = ""
        refilter(resetIndex: true)
        onChange?()
    }

    func cycleCharacter(_ delta: Int = 1) {
        selectedCharacter = Self.cycleOptional(selectedCharacter, in: availableCharacters, delta: delta)
        status = ""
        refilter(resetIndex: true)
        onChange?()
    }

    func cycleBank(_ delta: Int = 1) {
        selectedBank = Self.cycleOptional(selectedBank, in: availableBanks, delta: delta)
        status = ""
        refilter(resetIndex: true)
        onChange?()
    }

    func clearFilters() {
        selectedType = nil
        selectedCharacter = nil
        selectedBank = nil
        status = ""
        refilter(resetIndex: true)
        onChange?()
    }

    private static func cycleOptional(_ current: String?, in list: [String], delta: Int) -> String? {
        guard !list.isEmpty else { return nil }
        let all: [String?] = [nil] + list.map { Optional($0) }
        let idx = all.firstIndex(of: current) ?? 0
        let next = (idx + delta % all.count + all.count) % all.count
        return all[next]
    }

    func schedulePreview(immediate: Bool = false) {
        stopPreview()
        let path = currentPreset?.previewPath
        onPreviewFile?(path)
        guard autoPreview || immediate, let path else { return }
        if immediate {
            playPreview(path)
            return
        }
        let timer = Timer(timeInterval: 0.14, repeats: false) { [weak self] _ in
            self?.playPreview(path)
        }
        RunLoop.main.add(timer, forMode: .common)
        previewTimer = timer
    }

    func playPreview(_ path: String) {
        stopPreview()
        do {
            try player.play(URL(fileURLWithPath: path), volume: 0.85)
            status = "Previewing"
        } catch {
            status = "Preview unavailable: " + error.localizedDescription
        }
        onChange?()
    }

    func stopPreview() {
        previewTimer?.invalidate()
        previewTimer = nil
        player.stop()
    }

    func toggleAutoPreview() {
        autoPreview.toggle()
        if !autoPreview { stopPreview() } else { schedulePreview(immediate: true) }
        onChange?()
    }

    /// Build a PanelKit-ready ControlPage view model for the Pigments Browser.
    func browserCard(trackName: String) -> PigmentsBrowserView {
        let bankStart = (index / 8) * 8
        let slice = Array(filtered.dropFirst(bankStart).prefix(8))
        let rows = slice.enumerated().map { i, preset in
            PigmentsBrowserView.Item(name: (isFavorite(preset) ? "★ " : "") + preset.name, subtitle: preset.primaryType,
                                     selected: bankStart + i == index)
        }
        let current = currentPreset
        return PigmentsBrowserView(
            rows: rows,
            totalCount: filtered.count,
            selectedIndex: index,
            typeFilter: (collection == .all ? "" : collection.rawValue + " · ") + (selectedType ?? "Any type"),
            charFilter: selectedCharacter ?? "Any character",
            bankFilter: selectedBank ?? "Any bank",
            presetName: current.map { (isFavorite($0) ? "★ " : "") + $0.name }
                ?? (loading ? "Scanning Pigments…" : collection == .all ? "No Pigments presets" : "No \(collection.rawValue.lowercased()) presets"),
            author: current?.author ?? "",
            bank: current?.bank ?? "",
            types: current?.types ?? [],
            characters: current?.characters ?? [],
            macroNames: current?.macroNames ?? [],
            comment: current?.comment ?? "",
            autoPreview: autoPreview,
            status: status.isEmpty ? (trackName.isEmpty ? "" : "Loads onto \(trackName)") : status,
            canLoad: current != nil && !trackName.isEmpty
        )
    }

    static func parseNKSF(url: URL, previewsDir: URL) -> PigmentsPreset? {
        guard let file = try? NKSFFile(url: url) else { return nil }
        let preview = previewsDir.appendingPathComponent(url.lastPathComponent + ".ogg")
        return PigmentsPreset(name: file.name, author: file.author, bank: file.bankchain.dropFirst().first ?? file.bankchain.first ?? "Pigments",
                              types: file.types, characters: file.characters, comment: file.comment, nksfPath: url.path,
                              previewPath: FileManager.default.fileExists(atPath: preview.path) ? preview.path : nil,
                              macroNames: file.macroNames, id: PigmentsID.make(archive: file.archiveData))
    }
}

/// Plays Pigments' Ogg Vorbis previews. AVAudioPlayer opens them but can't play Vorbis, so decode the
/// short file with AVAudioFile and play the samples through an engine on the default output.
final class PreviewPlayer {
    enum Failure: LocalizedError {
        case empty
        var errorDescription: String? { "empty preview" }
    }

    private let engine = AVAudioEngine()
    private let node = AVAudioPlayerNode()
    private var format: AVAudioFormat?

    init() { engine.attach(node) }

    func play(_ url: URL, volume: Float) throws {
        let file = try AVAudioFile(forReading: url)
        guard file.length > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))
        else { throw Failure.empty }
        try file.read(into: buffer)
        node.stop()
        if format != buffer.format {
            engine.disconnectNodeOutput(node)
            engine.connect(node, to: engine.mainMixerNode, format: buffer.format)
            format = buffer.format
        }
        // The engine stops when the output device changes; start it again on the next preview.
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
        node.volume = volume
        node.scheduleBuffer(buffer, at: nil, options: .interrupts)
        node.play()
    }

    func stop() {
        node.stop()
    }
}
