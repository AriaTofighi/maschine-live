import Foundation

/// A mod matrix route, by destination and source token.
public struct PigmentsRouteID: Hashable {
    public init(destination: String, source: String) {
        self.destination = destination
        self.source = source
    }

    public let destination: String
    public let source: String
    public var key: String { "Modulations_\(destination)_\(source)_Amount" }
}

/// Structural edits waiting for Apply. Nothing here touches Live until then.
public struct PigmentsStagedEdits: Equatable {
    public init() {}

    /// Archive key (`Engine1_ModuleType`) -> type name.
    public var types = [String: String]()
    /// Archive key (`Filter1_Bypass`) -> bypassed.
    public var bypass = [String: Bool]()
    /// Engine number -> wavetable preset name.
    public var wavetables = [Int: String]()
    /// Engine number -> sample path (slot 1 of a Sample engine).
    public var samples = [Int: String]()
    /// Archive key (`Engine1_VA3Osc_Osc1Wave`) -> Analog oscillator wave name.
    public var waves = [String: String]()
    /// Route -> normalised amount (0.5 = no modulation).
    public var routeAdds = [PigmentsRouteID: Double]()
    public var routeEdits = [PigmentsRouteID: Double]()
    public var routeRemovals = Set<PigmentsRouteID>()

    public var count: Int { types.count + bypass.count + wavetables.count + samples.count + waves.count + routeAdds.count + routeEdits.count + routeRemovals.count }
    public var isEmpty: Bool { count == 0 }

    /// Writes the values read from Live (and, for Apply, the staged edits) into `base` by catalog key.
    public func updatedArchive(from base: PigmentsArchive, values: [Int: Double], paramAtIndex: [Int: CatalogParam], catalog: PigmentsCatalog) -> PigmentsArchive? {
        var archive = base
        for (index, value) in values.sorted(by: { $0.key < $1.key }) {
            guard let param = paramAtIndex[index], param.writable, let key = param.key else { continue }
            if let old = archive.double(key), abs(old - value) <= 1e-5 { continue }
            archive.setDouble(key, value)
        }
        guard !isEmpty else { return archive }
        let structure = PigmentsStructure(archive: archive, catalog: catalog)
        for (key, name) in types {
            let kind: PigmentsTypeKind = key.hasPrefix("Engine") ? .engine : key.hasPrefix("Filter") ? .filter : key.hasPrefix("Random") ? .random : .fx
            guard let value = structure.archiveValue(forType: name, kind: kind, catalog: catalog) else { return nil }
            archive.setDouble(key, value)
        }
        for (key, off) in bypass { archive.setDouble(key, off ? 1 : 0) }
        for (key, name) in waves {
            guard let value = PigmentsAnalogWave.value(for: name, version: archive.versionNumbers, catalog: catalog) else { return nil }
            archive.setDouble(key, value)
        }
        for (engine, name) in wavetables {
            // Factory states hold the name as a NUL padded blob (64 bytes); keep that form even when the key is new or empty,
            // and never let a numeric name land among the floats.
            let key = "Engine\(engine)_WavetablePresetName"
            var bytes = Array(name.utf8)
            let width = max(64, archive.blob(key)?.count ?? 0)
            bytes += [UInt8](repeating: 0, count: max(1, width - bytes.count))
            archive.setBlob(key, Data(bytes))
        }
        for (engine, path) in samples {
            guard let blob = PigmentsSampleObject.blob(path: path) else { return nil }
            // Slot 1 is what Pigments 3+ plays; the single legacy object is kept in step when it holds a sample.
            archive.setBlob("Engine\(engine)_GranularAudioSampleObject1", blob)
            let legacy = "Engine\(engine)_AudioSampleObject"
            if let old = archive.blob(legacy), PigmentsSampleObject.path(blob: old) != nil { archive.setBlob(legacy, blob) }
        }
        for id in routeRemovals {
            let prefix = "Modulations_\(id.destination)_\(id.source)"
            for suffix in ["_Amount", "_SideChain", "_SideChainAmount", "_Activated"] { _ = archive.remove(key: prefix + suffix) }
        }
        for (id, amount) in routeEdits {
            archive.setDouble(id.key, amount)
        }
        for (id, amount) in routeAdds {
            archive.insert(key: id.key, value: PigmentsArchive.floatToken(amount))
        }
        return archive
    }
}

extension PigmentsArchive {
    public func samplePath(engine: Int) -> String? {
        for key in ["Engine\(engine)_GranularAudioSampleObject1", "Engine\(engine)_AudioSampleObject"] {
            if let blob = blob(key), let path = PigmentsSampleObject.path(blob: blob) { return path }
        }
        return nil
    }
}
