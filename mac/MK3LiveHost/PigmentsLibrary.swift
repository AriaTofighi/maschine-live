import AVFoundation
import Foundation
import PanelKit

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

    init(marksURL: URL = PigmentsLibrary.marksURL) {
        self.marksURL = marksURL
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

    private struct CacheFile: Codable {
        let version: Int
        let count: Int
        let presets: [PigmentsPreset]
    }

    private let ioQueue = DispatchQueue(label: "mk3live.pigments-io", qos: .utility)
    private(set) var allPresets = [PigmentsPreset]()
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
        FileManager.default.fileExists(atPath: Self.defaultNKSDir.path)
    }

    var currentPreset: PigmentsPreset? {
        filtered.indices.contains(index) ? filtered[index] : nil
    }

    func loadIfNeeded() {
        guard !loaded && !loading else { return }
        loading = true
        let nksDir = Self.defaultNKSDir
        let cacheFile = Self.cacheURL
        ioQueue.async {
            let presets = Self.loadOrScan(nksDir: nksDir, cacheFile: cacheFile)
            DispatchQueue.main.async {
                self.allPresets = presets
                self.availableTypes = Array(Set(presets.flatMap(\.types))).sorted()
                self.availableCharacters = Array(Set(presets.flatMap(\.characters))).sorted()
                self.availableBanks = Array(Set(presets.map(\.bank).filter { !$0.isEmpty })).sorted()
                self.loading = false
                self.loaded = true
                self.refilter(resetIndex: true)
                self.onChange?()
            }
        }
    }

    func refilter(resetIndex: Bool) {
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
        schedulePreview()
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

    /// Exports a single Pigments preset into `<User Library>/Presets/Instruments/MK3Live Pigments/<Type>/<Name>.adg`
    /// using the Python exporter script (or cached existing .adg) and returns relative User Library segments.
    func ensureExportedADG(for preset: PigmentsPreset, libraryRoot: URL, templateADG: URL, completion: @escaping ([String]?) -> Void) {
        let typeFolder = Self.safeName(preset.primaryType)
        let fileName = Self.safeName(preset.name) + ".adg"
        let relParts = ["Presets", "Instruments", "MK3Live Pigments", typeFolder, fileName]
        let dest = relParts.reduce(libraryRoot) { $0.appendingPathComponent($1) }
        if FileManager.default.fileExists(atPath: dest.path) {
            completion(relParts)
            return
        }
        ioQueue.async {
            let ok = Self.writeADG(nksfPath: preset.nksfPath, macroNames: preset.macroNames, templateADG: templateADG, dest: dest)
            DispatchQueue.main.async { completion(ok ? relParts : nil) }
        }
    }

    static func safeName(_ text: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:*?\"<>|\\")
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: invalid).joined(separator: "-")
        return cleaned.isEmpty ? "Preset" : String(cleaned.prefix(80))
    }

    private static func writeADG(nksfPath: String, macroNames: [String], templateADG: URL, dest: URL) -> Bool {
        _ = macroNames
        guard let nksData = try? Data(contentsOf: URL(fileURLWithPath: nksfPath)),
              let archive = extractArchive(from: nksData),
              let templateGzip = try? Data(contentsOf: templateADG),
              let xmlData = gunzip(templateGzip),
              var xml = String(data: xmlData, encoding: .utf8) else { return false }
        let hex = archive.map { String(format: "%02X", $0) }.joined()
        for tag in ["ProcessorState", "ControllerState"] {
            guard let openRange = xml.range(of: "<\(tag)>"),
                  let closeRange = xml.range(of: "</\(tag)>", range: openRange.upperBound..<xml.endIndex) else { return false }
            xml.replaceSubrange(openRange.upperBound..<closeRange.lowerBound, with: hex)
        }
        guard let outXML = xml.data(using: .utf8), let gz = gzip(outXML) else { return false }
        do {
            try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try gz.write(to: dest, options: .atomic)
            return true
        } catch { return false }
    }

    // MARK: - NKSF RIFF + MsgPack Scanner

    private static func loadOrScan(nksDir: URL, cacheFile: URL) -> [PigmentsPreset] {
        guard let urls = try? FileManager.default.contentsOfDirectory(at: nksDir, includingPropertiesForKeys: nil)
            .filter({ $0.pathExtension.lowercased() == "nksf" })
            .sorted(by: { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending })
        else { return [] }
        if let data = try? Data(contentsOf: cacheFile),
           let cached = try? JSONDecoder().decode(CacheFile.self, from: data),
           cached.version == 1, cached.count == urls.count {
            return cached.presets
        }
        let previewsDir = nksDir.appendingPathComponent(".previews")
        var result = [PigmentsPreset]()
        result.reserveCapacity(urls.count)
        for url in urls {
            if let preset = parseNKSF(url: url, previewsDir: previewsDir) {
                result.append(preset)
            }
        }
        try? FileManager.default.createDirectory(at: cacheFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let encoded = try? JSONEncoder().encode(CacheFile(version: 1, count: urls.count, presets: result)) {
            try? encoded.write(to: cacheFile, options: .atomic)
        }
        return result
    }

    static func parseNKSF(url: URL, previewsDir: URL) -> PigmentsPreset? {
        guard let data = try? Data(contentsOf: url), data.count > 20 else { return nil }
        guard String(data: data[0..<4], encoding: .ascii) == "RIFF",
              String(data: data[8..<12], encoding: .ascii) == "NIKS" else { return nil }
        var nisiDict: [String: Any]?
        var macroNames = ["Macro 1", "Macro 2", "Macro 3", "Macro 4"]
        var pos = 12
        while pos + 8 <= data.count {
            let cid = String(data: data[pos..<(pos + 4)], encoding: .ascii) ?? ""
            let sz = Int(data.readUInt32LE(at: pos + 4))
            let start = pos + 8
            let end = min(data.count, start + sz)
            if cid == "NISI", end > start + 4 {
                var cursor = start + 4
                nisiDict = decodeMsgPack(data, pos: &cursor, limit: end) as? [String: Any]
            } else if cid == "PCHK", end > start {
                macroNames = extractMacroNames(from: data[start..<end])
            }
            pos = start + sz + (sz & 1)
        }
        let name = (nisiDict?["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = (name?.isEmpty == false) ? name! : url.deletingPathExtension().lastPathComponent
        let author = (nisiDict?["author"] as? String) ?? ""
        let bankchain = (nisiDict?["bankchain"] as? [Any])?.compactMap { $0 as? String } ?? []
        let bank = bankchain.count >= 2 ? bankchain[1] : (bankchain.first ?? "Pigments")
        let types = extractTagList(nisiDict?["types"])
        let chars = extractTagList(nisiDict?["characters"])
        let comment = (nisiDict?["comment"] as? String) ?? ""
        let previewURL = previewsDir.appendingPathComponent(url.lastPathComponent + ".ogg")
        let previewPath = FileManager.default.fileExists(atPath: previewURL.path) ? previewURL.path : nil
        return PigmentsPreset(name: finalName, author: author, bank: bank, types: types,
                              characters: chars, comment: comment, nksfPath: url.path,
                              previewPath: previewPath, macroNames: macroNames)
    }

    private static func extractTagList(_ raw: Any?) -> [String] {
        guard let arr = raw as? [Any] else { return [] }
        var out = [String]()
        for item in arr {
            if let s = item as? String, !s.isEmpty { out.append(s) }
            else if let nested = item as? [Any], let first = nested.first as? String, !first.isEmpty { out.append(first) }
        }
        return out
    }

    private static func extractArchive(from nksData: Data) -> Data? {
        var pos = 12
        while pos + 8 <= nksData.count {
            let cid = String(data: nksData[pos..<(pos + 4)], encoding: .ascii) ?? ""
            let sz = Int(nksData.readUInt32LE(at: pos + 4))
            let start = pos + 8
            let end = min(nksData.count, start + sz)
            if cid == "PCHK", end > start {
                let marker = Data("22 serialization::archive".utf8)
                if let range = nksData.range(of: marker, in: start..<end) {
                    return nksData.subdata(in: range.lowerBound..<end)
                }
            }
            pos = start + sz + (sz & 1)
        }
        return nil
    }

    private static func extractMacroNames(from slice: Data) -> [String] {
        var names = ["Macro 1", "Macro 2", "Macro 3", "Macro 4"]
        for m in 1...4 {
            let key = Data("Macro\(m)_Name ".utf8)
            guard let range = slice.range(of: key) else { continue }
            // Format: "Macro1_Name 16 Timbre\0\0..."
            var p = range.upperBound
            while p < slice.endIndex && slice[p] != 0x20 { p += 1 } // skip length digits
            if p < slice.endIndex { p += 1 }
            let textStart = p
            let limit = min(slice.endIndex, textStart + 24)
            while p < limit && slice[p] >= 0x20 && slice[p] < 0x7F { p += 1 }
            if p > textStart, let label = String(data: slice[textStart..<p], encoding: .utf8)?.trimmingCharacters(in: .whitespaces), !label.isEmpty {
                names[m - 1] = label
            }
        }
        return names
    }

    private static func decodeMsgPack(_ data: Data, pos: inout Int, limit: Int) -> Any? {
        guard pos < limit else { return nil }
        let b = data[pos]; pos += 1
        if b <= 0x7F { return Int(b) }
        if b >= 0xE0 { return Int(Int8(bitPattern: b)) }
        switch b {
        case 0x80...0x8F: return decodeMap(data, count: Int(b & 0x0F), pos: &pos, limit: limit)
        case 0x90...0x9F: return decodeArray(data, count: Int(b & 0x0F), pos: &pos, limit: limit)
        case 0xA0...0xBF: return decodeString(data, count: Int(b & 0x1F), pos: &pos, limit: limit)
        case 0xC0: return NSNull()
        case 0xC2: return false
        case 0xC3: return true
        case 0xCC: guard pos < limit else { return nil }; let v = Int(data[pos]); pos += 1; return v
        case 0xCD: guard pos + 2 <= limit else { return nil }; let v = Int(data[pos]) << 8 | Int(data[pos + 1]); pos += 2; return v
        case 0xCE:
            guard pos + 4 <= limit else { return nil }
            let v = (Int(data[pos]) << 24) | (Int(data[pos + 1]) << 16) | (Int(data[pos + 2]) << 8) | Int(data[pos + 3])
            pos += 4; return v
        case 0xD9: guard pos < limit else { return nil }; let n = Int(data[pos]); pos += 1; return decodeString(data, count: n, pos: &pos, limit: limit)
        case 0xDA: guard pos + 2 <= limit else { return nil }; let n = Int(data[pos]) << 8 | Int(data[pos + 1]); pos += 2; return decodeString(data, count: n, pos: &pos, limit: limit)
        case 0xDC: guard pos + 2 <= limit else { return nil }; let n = Int(data[pos]) << 8 | Int(data[pos + 1]); pos += 2; return decodeArray(data, count: n, pos: &pos, limit: limit)
        case 0xDE: guard pos + 2 <= limit else { return nil }; let n = Int(data[pos]) << 8 | Int(data[pos + 1]); pos += 2; return decodeMap(data, count: n, pos: &pos, limit: limit)
        default: return nil
        }
    }

    private static func decodeString(_ data: Data, count: Int, pos: inout Int, limit: Int) -> String {
        let end = min(limit, pos + count)
        let s = String(data: data[pos..<end], encoding: .utf8) ?? ""
        pos = end
        return s
    }

    private static func decodeArray(_ data: Data, count: Int, pos: inout Int, limit: Int) -> [Any] {
        var out = [Any]()
        out.reserveCapacity(count)
        for _ in 0..<count {
            guard let item = decodeMsgPack(data, pos: &pos, limit: limit) else { break }
            out.append(item)
        }
        return out
    }

    private static func decodeMap(_ data: Data, count: Int, pos: inout Int, limit: Int) -> [String: Any] {
        var out = [String: Any]()
        for _ in 0..<count {
            guard let key = decodeMsgPack(data, pos: &pos, limit: limit) as? String,
                  let val = decodeMsgPack(data, pos: &pos, limit: limit) else { break }
            out[key] = val
        }
        return out
    }

    // MARK: - Minimal gzip/gunzip via system /usr/bin/gzip (zero external dependencies)

    private static func gunzip(_ data: Data) -> Data? {
        runPipe("/usr/bin/gzip", args: ["-dc"], input: data)
    }

    private static func gzip(_ data: Data) -> Data? {
        runPipe("/usr/bin/gzip", args: ["-1", "-c"], input: data)
    }

    private static func runPipe(_ exe: String, args: [String], input: Data) -> Data? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        let inPipe = Pipe(), outPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        DispatchQueue.global(qos: .userInitiated).async {
            inPipe.fileHandleForWriting.write(input)
            try? inPipe.fileHandleForWriting.close()
        }
        let out = outPipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return p.terminationStatus == 0 ? out : nil
    }
}

private extension Data {
    func readUInt32LE(at offset: Int) -> UInt32 {
        UInt32(self[offset]) | (UInt32(self[offset + 1]) << 8) | (UInt32(self[offset + 2]) << 16) | (UInt32(self[offset + 3]) << 24)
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
