import Foundation

/// Saved Pigments state archives by id (`<directory>/<id>.state`). Ids of factory presets resolve through an NKS index.
public final class PigmentsStateStore {
    public static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MK3Live/Pigments", isDirectory: true)
    }

    public let directory: URL
    /// Maps an id to the factory NKSF whose archive hashes to it.
    public var nksResolver: ((String) -> URL?)?
    private let lock = NSLock()

    public init(directory: URL = PigmentsStateStore.defaultDirectory) {
        self.directory = directory
    }

    private func url(_ id: String) -> URL { directory.appendingPathComponent("\(id).state") }

    /// Writes the archive (once; an existing file for the same id is left alone) and returns its id.
    @discardableResult
    public func save(_ archive: Data) -> String {
        let id = PigmentsID.make(archive: archive)
        lock.lock()
        defer { lock.unlock() }
        let target = url(id)
        if !FileManager.default.fileExists(atPath: target.path) {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try? archive.write(to: target, options: .atomic)
        }
        return id
    }

    /// The archive for `id`: the saved file if it still hashes to the id, else the factory preset the resolver names.
    public func load(id: String) -> Data? {
        if let data = try? Data(contentsOf: url(id)), PigmentsID.make(archive: data) == id { return data }
        if let nks = nksResolver?(id), let data = try? NKSFFile(url: nks).archiveData {
            if PigmentsID.make(archive: data) == id { return data }
        }
        return nil
    }

    public func has(id: String) -> Bool {
        FileManager.default.fileExists(atPath: url(id).path) || nksResolver?(id) != nil
    }

    /// One archive can back several Racks with different exposed parameters.
    public struct SavedWindow: Codable, Equatable {
        public let params: [Int]
        public let boost: Set<String>
    }

    private struct Layouts: Codable {
        var windows: [SavedWindow] = []
        var legacyBoost: Set<String> = []
    }

    private func layouts(_ id: String) -> Layouts {
        let url = directory.appendingPathComponent("\(id).boost.json")
        guard let data = try? Data(contentsOf: url) else { return Layouts() }
        let decoder = JSONDecoder()
        if let saved = try? decoder.decode(Layouts.self, from: data) { return saved }
        return Layouts(legacyBoost: (try? decoder.decode(Set<String>.self, from: data)) ?? [])
    }

    public func savedWindows(for id: String) -> (windows: [SavedWindow], legacyBoost: Set<String>) {
        let saved = layouts(id)
        return (saved.windows, saved.legacyBoost)
    }

    public func saveWindow(_ window: PigmentsWindow, boost: Set<String>, id: String) {
        let record = SavedWindow(params: window.params.map(\.id), boost: boost)
        lock.lock()
        defer { lock.unlock() }
        var saved = layouts(id)
        if saved.windows.contains(record) { return }
        saved.windows.insert(record, at: 0)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(saved).write(to: directory.appendingPathComponent("\(id).boost.json"), options: .atomic)
    }
}
