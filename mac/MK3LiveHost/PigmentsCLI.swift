import Foundation
import PigmentsKit

enum PigmentsCLI {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    static func usage() -> Never {
        FileHandle.standardError.write(Data("""
        usage: MK3LiveHost --pigments-tool export --nks-dir D --library L --template T [--force] [--limit N] [--window N] [--catalog C]
               MK3LiveHost --pigments-tool adg --nksf F --out O [--template T] [--catalog C] [--window N]
               MK3LiveHost --pigments-tool inspect --nksf F [--catalog C] [--window N] [--params]
               MK3LiveHost --pigments-tool id --nksf F
               MK3LiveHost --pigments-tool verify --nks-dir D [--catalog C] [--reference-routes F]

        """.utf8))
        exit(2)
    }

    struct Options {
        var values = [String: String]()
        var flags = Set<String>()

        init(_ args: ArraySlice<String>) {
            var i = args.startIndex
            while i < args.endIndex {
                let a = args[i]
                guard a.hasPrefix("--") else { usage() }
                let name = String(a.dropFirst(2))
                if ["force", "params"].contains(name) {
                    flags.insert(name)
                    i += 1
                } else {
                    guard i + 1 < args.endIndex else { usage() }
                    values[name] = args[i + 1]
                    i += 2
                }
            }
        }

        func url(_ name: String) -> URL? { values[name].map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } }
    }

    static func loadCatalog(_ o: Options) throws -> PigmentsCatalog {
        if let url = o.url("catalog") { return try PigmentsCatalog(url: url) }
        guard let catalog = PigmentsCatalog.bundled() else { throw Failure("catalog.json not found (pass --catalog)") }
        return catalog
    }

    static func limit(_ o: Options) throws -> Int {
        guard let text = o.values["window"] else { return 128 }
        guard let n = Int(text), n > 0 else { throw Failure("--window needs a positive number") }
        return n
    }

    static func runExport(_ o: Options) throws {
        guard let nksDir = o.url("nks-dir"), let library = o.url("library") else { usage() }
        guard let templateURL = o.url("template") ?? PigmentsExporter.defaultTemplateURL() else { throw Failure("--template is required") }
        let catalog = try loadCatalog(o)
        let n = try limit(o)
        let template = try ADGWriter.Template(gzipped: Data(contentsOf: templateURL))
        var files = try FileManager.default.contentsOfDirectory(at: nksDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "nksf" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        if let cap = o.values["limit"].flatMap(Int.init), cap > 0 { files = Array(files.prefix(cap)) }
        let failures = PigmentsExporter.export(files: files, library: library, catalog: catalog, template: template, limit: n, force: o.flags.contains("force"))
        print("Exported \(files.count - failures.count) Pigments racks to \(library.path)/Presets/Instruments/MK3Live Pigments")
        if !failures.isEmpty { throw Failure(failures.prefix(20).joined(separator: "\n") + "\n\(failures.count) preset(s) failed") }
    }

    static func runADG(_ o: Options) throws {
        guard let nksf = o.url("nksf") else { usage() }
        let file = try NKSFFile(url: nksf)
        guard let out = o.url("out") ?? o.url("library").map({ PigmentsExporter.target(for: file, library: $0) }) else { usage() }
        guard let templateURL = o.url("template") ?? PigmentsExporter.defaultTemplateURL() else { throw Failure("--template is required") }
        let catalog = try loadCatalog(o)
        let template = try ADGWriter.Template(gzipped: Data(contentsOf: templateURL))
        let built = try PigmentsExporter.compileRack(archive: file.archiveData, catalog: catalog, template: template, limit: try limit(o))
        try FileManager.default.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        try built.data.write(to: out, options: .atomic)
        print(out.path)
    }

    static func runInspect(_ o: Options) throws {
        guard let nksf = o.url("nksf") else { usage() }
        let catalog = try loadCatalog(o)
        let file = try NKSFFile(url: nksf)
        let archive = try PigmentsArchive(data: file.archiveData)
        let s = PigmentsStructure(archive: archive, catalog: catalog)
        let window = WindowCompiler.compile(structure: s, catalog: catalog, limit: try limit(o))
        print("\(file.name)  [\(file.types.joined(separator: ", "))]")
        print("id \(PigmentsID.make(archive: archive.serialized()))  saved by Pigments \(archive.version ?? "?")  \(archive.floatCount) values + \(archive.blobCount) blobs")
        for n in 1...2 { print("Engine \(n): \(s.engineType(n) ?? "?")\(s.engineBypassed(n) ? " (bypassed)" : "")") }
        for n in 1...2 { print("Filter \(n): \(s.filterType(n) ?? "?")\(s.filterBypassed(n) ? " (bypassed)" : "")") }
        for slot in 1...9 { print("FX \(WindowCompiler.fxSections[slot - 1]): \(s.fxType(slot: slot) ?? "?")\(s.fxBypassed(slot) ? " (bypassed)" : "")") }
        print("Utility: \(s.utilityOn ? "on" : "off")   Macros: \(s.macroNames.joined(separator: ", "))")
        print("Routes (\(s.routes.count)):")
        for r in s.routes { print(String(format: "  %@ <- %@  %.3f", r.destination, r.source, r.amount)) }
        print("Window: \(window.params.count) of \(window.limit) parameters")
        for section in window.sections {
            let live = section.subpages.reduce(0) { $0 + $1.slots.compactMap { $0?.liveIndex }.count }
            let hidden = section.hiddenCount
            print("  \(section.title) (\(section.id)): \(live) live, \(hidden) hidden; pages: \(section.subpages.map(\.title).joined(separator: " · "))")
        }
        if o.flags.contains("params") {
            for (i, p) in window.params.enumerated() { print(String(format: "  %3d  %5d  %@", i + 1, p.id, p.name)) }
        }
    }

    static func run(_ args: [String]) {
        guard args.count >= 2 else { usage() }
        do {
            let options = Options(args.dropFirst(2))
            switch args[1] {
            case "verify": try verify(options)
            case "export": try runExport(options)
            case "adg": try runADG(options)
            case "inspect": try runInspect(options)
            case "id":
                guard let nksf = options.url("nksf") else { usage() }
                print(PigmentsID.make(archive: try NKSFFile(url: nksf).archiveData))
            default: usage()
            }
        } catch {
            FileHandle.standardError.write(Data("pigments-tool: \(error)\n".utf8))
            exit(1)
        }
    }
}
