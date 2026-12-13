import Foundation

public enum PigmentsExporter {
    public static func safeName(_ text: String) -> String {
        let invalid = CharacterSet(charactersIn: "/:*?\"<>|\\")
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .components(separatedBy: invalid).joined(separator: "-")
        return cleaned.isEmpty ? "Preset" : String(cleaned.prefix(80))
    }

    public static func defaultTemplateURL() -> URL? {
        if let bundled = Bundle.main.url(forResource: "MK3PigmentsTemplate", withExtension: "adg") { return bundled }
        let paths = [".local/MK3PigmentsTemplate.adg", "dist/MK3 Studio Bench Project/MK3 Pigments.adg"]
        var starts = [URL(fileURLWithPath: FileManager.default.currentDirectoryPath)]
        if let exe = Bundle.main.executableURL { starts.append(exe.resolvingSymlinksInPath().deletingLastPathComponent()) }
        for start in starts {
            var dir = start
            for _ in 0..<10 {
                for path in paths {
                    let candidate = dir.appendingPathComponent(path)
                    if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
                }
                let parent = dir.deletingLastPathComponent()
                if parent == dir { break }
                dir = parent
            }
        }
        return nil
    }

    public struct CompiledRack {
        public let data: Data
        public let id: String
        public let window: PigmentsWindow
        public let structure: PigmentsStructure
    }

    /// Compile the window and embed its source archive and ID in the Rack.
    public static func compileRack(archive: Data, boost: Set<String> = [], catalog: PigmentsCatalog, template: ADGWriter.Template, limit: Int = 128) throws -> CompiledRack {
        let parsed = try PigmentsArchive(data: archive)
        let structure = PigmentsStructure(archive: parsed, catalog: catalog)
        let window = WindowCompiler.compile(structure: structure, catalog: catalog, limit: limit, boost: boost)
        let id = PigmentsID.make(archive: archive)
        let rack = try ADGWriter.write(template: template, archive: archive, window: window, id: id, macroNames: structure.macroNames, catalog: catalog)
        return CompiledRack(data: rack, id: id, window: window, structure: structure)
    }
    public static func target(for file: NKSFFile, library: URL) -> URL {
        library.appendingPathComponent("Presets/Instruments/MK3Live Pigments")
            .appendingPathComponent(safeName(file.types.first ?? "Unsorted"))
            .appendingPathComponent(safeName(file.name) + ".adg")
    }

    public static func export(files: [URL], library: URL, catalog: PigmentsCatalog, template: ADGWriter.Template,
                              limit: Int = 128, force: Bool, store: PigmentsStateStore? = nil,
                              progress: (Int, Int) -> Void = { _, _ in }) -> [String] {
        let lock = NSLock()
        var completed = 0, failures = [String]()
        DispatchQueue.concurrentPerform(iterations: files.count) { index in
            let url = files[index]
            var failure: String?
            do {
                let file = try NKSFFile(url: url)
                let output = target(for: file, library: library)
                let id = PigmentsID.make(archive: file.archiveData)
                if force || !hasRack(output, id: id) {
                    let rack = try compileRack(archive: file.archiveData, catalog: catalog, template: template, limit: limit)
                    try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try rack.data.write(to: output, options: .atomic)
                    if let store {
                        store.save(file.archiveData)
                        store.saveWindow(rack.window, boost: [], id: rack.id)
                    }
                }
            } catch { failure = "\(url.lastPathComponent): \(error)" }
            lock.lock()
            if let failure { failures.append(failure) }
            completed += 1
            if completed % 25 == 0 || completed == files.count { progress(completed, files.count) }
            lock.unlock()
        }
        return failures.sorted()
    }

    private static func hasRack(_ url: URL, id: String) -> Bool {
        guard let data = try? Data(contentsOf: url), let xml = try? Gzip.decompress(data) else { return false }
        return xml.range(of: Data(PigmentsID.chainName(id: id).utf8)) != nil
    }
}
