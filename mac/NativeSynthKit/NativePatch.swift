import Foundation

/// A native synth sound saved by the MK3: Live's raw values by parameter name, the LOM properties, and Wavetable's
/// matrix routes. Names, not indices, so a patch survives a Live update that reorders parameters.
public struct NativePatch: Codable, Equatable {
    public var version: Int
    public var cls: String
    public var name: String
    public var liveVersion: String?
    public var values: [String: Double]
    public var props: [String: Double]
    /// Wavetable: target parameter name -> [source index: amount −1…1].
    public var matrix: [String: [String: Double]]

    public init(cls: String, name: String, liveVersion: String? = nil, values: [String: Double], props: [String: Double] = [:],
                matrix: [String: [String: Double]] = [:]) {
        self.version = 1
        self.cls = cls
        self.name = name
        self.liveVersion = liveVersion
        self.values = values
        self.props = props
        self.matrix = matrix
    }

    /// `[[index, raw]]` for this synth's parameter list: names the synth lacks are skipped, Device On never written.
    public func writes(names: [String]) -> (values: [[Double]], missing: [String]) {
        var lookup: [String: Int] = [:]
        for (i, n) in names.enumerated() where i > 0 && lookup[n] == nil { lookup[n] = i }
        var out: [[Double]] = []
        var missing: [String] = []
        for (name, value) in values.sorted(by: { $0.key < $1.key }) {
            if let i = lookup[name] { out.append([Double(i), value]) } else { missing.append(name) }
        }
        return (out.sorted { $0[0] < $1[0] }, missing)
    }
}

/// `~/Library/Application Support/MK3Live/Native/<Class>/<name>.json`.
public struct NativePatchStore {
    public var root: URL

    public init(root: URL = NativePatchStore.defaultRoot) {
        self.root = root
    }

    public static var defaultRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MK3Live/Native", isDirectory: true)
    }

    public func folder(_ cls: String) -> URL { root.appendingPathComponent(cls, isDirectory: true) }

    public static func fileName(_ name: String) -> String {
        let cleaned = name.map { "/:\\".contains($0) ? "-" : $0 }
        return String(cleaned).trimmingCharacters(in: .whitespacesAndNewlines).prefix(64) + ".json"
    }

    /// Patch names for a class, alphabetically.
    public func list(_ cls: String) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder(cls), includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.map { $0.deletingPathExtension().lastPathComponent }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    public func load(_ cls: String, name: String) throws -> NativePatch {
        let url = folder(cls).appendingPathComponent(Self.fileName(name))
        return try JSONDecoder().decode(NativePatch.self, from: Data(contentsOf: url))
    }

    public func exists(_ cls: String, name: String) -> Bool {
        FileManager.default.fileExists(atPath: folder(cls).appendingPathComponent(Self.fileName(name)).path)
    }

    @discardableResult
    public func save(_ patch: NativePatch) throws -> URL {
        try FileManager.default.createDirectory(at: folder(patch.cls), withIntermediateDirectories: true)
        let url = folder(patch.cls).appendingPathComponent(Self.fileName(patch.name))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(patch).write(to: url, options: .atomic)
        return url
    }
}
