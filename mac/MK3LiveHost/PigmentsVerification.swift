import Foundation
import PigmentsKit

extension PigmentsCLI {
    static func verify(_ options: Options) throws {
        guard let directory = options.url("nks-dir") else { usage() }
        let catalog = try loadCatalog(options)
        var report = ArchiveReport(catalog: catalog)
        for file in try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            where file.pathExtension.lowercased() == "nksf" {
            do { try report.inspect(file) }
            catch { throw Failure("\(file.lastPathComponent): \(error)") }
        }
        let reference = try options.url("reference-routes").map {
            try JSONDecoder().decode([String].self, from: Data(contentsOf: $0))
        } ?? []
        let json = try JSONSerialization.data(withJSONObject: report.result(reference: reference), options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: json, as: UTF8.self))
    }
}

private struct ArchiveReport {
    let catalog: PigmentsCatalog
    let sources: [String]
    var archives = 0
    var keys = Set<String>()
    var badEnums = [String: Int]()
    var decoded = [String: [String: Int]]()
    var wavetables = [String: Int]()
    var samples = [String: Int]()
    var suffixes = [String: Int]()
    var routeSources = Set<String>()
    var destinations = Set<String>()
    var fxCoverage = [String: Int]()

    init(catalog: PigmentsCatalog) {
        self.catalog = catalog
        sources = catalog.modSources.map(\.token).sorted { $0.count > $1.count }
    }

    private func route(_ key: String) -> (source: String, destination: String, suffix: String)? {
        guard key.hasPrefix("Modulations_"), let end = key.lastIndex(of: "_") else { return nil }
        let suffix = String(key[key.index(after: end)...])
        guard ["Amount", "Activated", "SideChainAmount", "SideChain"].contains(suffix) else { return nil }
        let body = key[..<end].dropFirst("Modulations_".count)
        guard let source = sources.first(where: { body.hasSuffix("_" + $0) }) else { return nil }
        return (source, String(body.dropLast(source.count + 1)), suffix)
    }

    mutating func inspect(_ file: URL) throws {
        let data = try NKSFFile(url: file).archiveData
        let archive = try PigmentsArchive(data: data)
        guard archive.serialized() == data else { throw PigmentsCLI.Failure("Archive failed byte-for-byte round trip") }
        archives += 1
        let version = archive.versionNumbers
        var fx = [String: String]()
        for (kind, prefix, slots) in [(PigmentsTypeKind.engine, "Engine", 2), (.filter, "Filter", 2), (.fx, "FX", 9), (.random, "Random", 3)] {
            let items = kind.items(in: catalog, version: version)
            for slot in 1...slots {
                let token = "\(prefix)\(slot)"
                let scaled = (archive.double(token + "_ModuleType") ?? 0) * Double(items.count - 1)
                let rounded = scaled.rounded()
                let valid = rounded >= 0 && rounded < Double(items.count) && abs(scaled - rounded) <= 0.02
                let name = valid ? items[Int(rounded)] : "BAD"
                decoded[kind.rawValue, default: [:]][name, default: 0] += 1
                if !valid { badEnums[kind.rawValue, default: 0] += 1 }
                if kind == .fx { fx[token] = name }
                if kind == .engine {
                    let filled = !(archive.value(token + "_WavetablePresetName") ?? "").isEmpty
                    wavetables["\(name)/nonEmptyName=\(filled ? "True" : "False")", default: 0] += 1
                }
            }
        }
        for key in archive.keys() {
            keys.insert(key)
            if key.contains("AudioSampleObject"), let blob = archive.blob(key),
               let path = PigmentsSampleObject.path(blob: blob), let folder = path.split(separator: "/").first {
                samples[String(folder), default: 0] += 1
            }
            guard let r = route(key) else { continue }
            suffixes[r.suffix, default: 0] += 1
            routeSources.insert(r.source)
            destinations.insert(r.destination)
            let parts = r.destination.split(separator: " ")
            if r.suffix == "Amount", parts.count == 2, parts[1].hasPrefix("Mod"), let type = fx[String(parts[0])] {
                let covered = catalog.destinationByToken[r.destination]?.paramIdByType?[type] != nil
                fxCoverage[covered ? "covered" : "uncovered", default: 0] += 1
                if !covered { fxCoverage["uncovered \(type) \(parts[1])", default: 0] += 1 }
            }
        }
    }

    func result(reference: [String]) -> [String: Any] {
        let writable = catalog.params.filter(\.writable)
        let absent = writable.filter { !keys.contains($0.key ?? "") }
        let present = writable.count - absent.count
        let refs = reference.compactMap(route)
        return [
            "archives": archives, "writableParams": writable.count, "writableKeysSeenInArchives": present,
            "writableKeysCoveragePercent": (10000 * Double(present) / Double(max(1, writable.count))).rounded() / 100,
            "writableKeysNeverSeen": absent.map { [$0.id as Any, $0.key as Any] },
            "undecodableEnumValues": badEnums, "decodedCounts": decoded, "wavetableNameVsEngineType": wavetables,
            "samplePathTopFolders": samples, "routeSuffixes": suffixes, "routeSourcesObserved": routeSources.sorted(),
            "routeDestinationsObserved": destinations.count, "routeDestinationsList": destinations.sorted(),
            "routeDestinationsMissingFromCatalog": destinations.subtracting(catalog.destinationByToken.keys).sorted(),
            "fxModRoutes": fxCoverage, "referenceRouteSources": Set(refs.map(\.source)).sorted(),
            "referenceRouteDestinations": Set(refs.map(\.destination)).count
        ]
    }
}
