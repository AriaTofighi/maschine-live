import Foundation
import XCTest
@testable import PigmentsKit

final class ADGWriterTests: XCTestCase {
    private func template() throws -> Data { try Fixtures.data("template.adg") }

    private func hexDecode(_ s: String) -> Data {
        let chars = Array(s.utf8.filter { $0 > 32 })
        func v(_ c: UInt8) -> UInt8 { c <= 57 ? c - 48 : (c | 32) - 87 }
        return Data(stride(from: 0, to: chars.count - 1, by: 2).map { v(chars[$0]) << 4 | v(chars[$0 + 1]) })
    }

    private func build(limit: Int = 128) throws -> (xml: XMLDocument, window: PigmentsWindow, archive: Data, id: String, gz: Data) {
        let catalog = try Fixtures.catalog()
        let archive = try Fixtures.data("small-7.0.state")
        let structure = PigmentsStructure(archive: try PigmentsArchive(data: archive), catalog: catalog)
        let window = WindowCompiler.compile(structure: structure, catalog: catalog, limit: limit)
        let id = PigmentsID.make(archive: archive)
        let gz = try ADGWriter.write(template: template(), archive: archive, window: window, id: id, macroNames: structure.macroNames)
        let xml = try XMLDocument(data: Gzip.decompress(gz), options: [])
        return (xml, window, archive, id, gz)
    }

    private func strings(_ doc: XMLDocument, _ xpath: String) throws -> [String] {
        try doc.nodes(forXPath: xpath).compactMap { ($0 as? XMLElement)?.stringValue ?? $0.stringValue }
    }

    func testGzipOutputIsAValidGzipFile() throws {
        let gz = try build().gz
        XCTAssertEqual(Array(gz.prefix(2)), [0x1F, 0x8B])
        // The system gzip agrees.
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        p.arguments = ["-dc"]
        let input = Pipe(), output = Pipe()
        p.standardInput = input
        p.standardOutput = output
        try p.run()
        input.fileHandleForWriting.write(gz)
        try input.fileHandleForWriting.close()
        let out = output.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0)
        XCTAssertEqual(out, try Gzip.decompress(gz))
    }

    func testParameterSettingsMatchTheWindow() throws {
        let b = try build()
        let items = try b.xml.nodes(forXPath: "//Vst3Preset/ParameterSettings/PluginParameterSettings")
        XCTAssertEqual(items.count, b.window.params.count)
        XCTAssertGreaterThan(items.count, 60)
        for (i, node) in items.enumerated() {
            let e = try XCTUnwrap(node as? XMLElement)
            XCTAssertEqual(e.attribute(forName: "Id")?.stringValue, "\(i)")
            func value(_ name: String) -> String? { e.elements(forName: name).first?.attribute(forName: "Value")?.stringValue }
            XCTAssertEqual(value("Index"), "\(i)")
            XCTAssertEqual(value("VisualIndex"), "\(i)")
            XCTAssertEqual(value("ParameterId"), "\(b.window.params[i].id)")
            XCTAssertEqual(value("MacroControlIndex"), "-1")
            XCTAssertEqual(value("Type"), "PluginFloatParameter")
        }
        XCTAssertEqual(try b.xml.nodes(forXPath: "//Vst3Preset/StoredAllParameters/@Value").first?.stringValue, "true")
    }

    func testWindowLimitControlsParameterSettingsCount() throws {
        let b = try build(limit: 17)
        XCTAssertEqual(try b.xml.nodes(forXPath: "//PluginParameterSettings").count, 17)
    }

    func testStateIsWrittenAsHex() throws {
        let b = try build()
        let processor = try strings(b.xml, "//Vst3Preset/ProcessorState").first ?? ""
        let controller = try strings(b.xml, "//Vst3Preset/ControllerState").first ?? ""
        XCTAssertEqual(hexDecode(processor), b.archive)
        XCTAssertEqual(hexDecode(controller), b.archive)
        XCTAssertEqual(processor, processor.uppercased())
        XCTAssertEqual(PigmentsID.make(archive: hexDecode(processor)), b.id, "the id of the state in the .adg is the id in the chain name")
        XCTAssertEqual(try PigmentsArchive(data: hexDecode(processor)).serialized(), b.archive)
    }

    func testChainNameCarriesTheId() throws {
        let b = try build()
        let names = try b.xml.nodes(forXPath: "//InstrumentBranchPreset/Name/@Value").map { $0.stringValue ?? "" }
        XCTAssertEqual(names, ["Pigments · \(b.id)"])
        XCTAssertEqual(PigmentsID.parse(chainName: names[0]), b.id)
        XCTAssertEqual(b.id.count, 12)
    }

    func testRackIsUnityAndMacrosHidden() throws {
        let b = try build()
        XCTAssertEqual(try b.xml.nodes(forXPath: "//AreMacroControlsVisible/@Value").first?.stringValue, "false")
        XCTAssertEqual(try b.xml.nodes(forXPath: "//AreDevicesVisible/@Value").first?.stringValue, "true")
        XCTAssertEqual(try b.xml.nodes(forXPath: "//MixerPreset//Volume/Manual/@Value").first?.stringValue, "1")
        XCTAssertEqual(try b.xml.nodes(forXPath: "//MixerPreset//Volume/KeyMidi").count, 0)
        for i in 0..<16 {
            XCTAssertEqual(try b.xml.nodes(forXPath: "//InstrumentGroupDevice/MacroControls.\(i)/Manual/@Value").first?.stringValue, "0", "macro \(i)")
        }
        XCTAssertEqual(try b.xml.nodes(forXPath: "//Vst3Preset/Uid/Fields.0/@Value").first?.stringValue, "1098019957", "plug-in identity is untouched")
    }

    func testWritingIsIdempotentOnAnAlreadyPatchedTemplate() throws {
        let b = try build()
        let again = try ADGWriter.write(template: b.gz, archive: b.archive, window: b.window, id: b.id, macroNames: [])
        XCTAssertEqual(try Gzip.decompress(again), try Gzip.decompress(b.gz))
    }

    func testNilWindowUsesTheDefaultWindow() throws {
        let catalog = try Fixtures.catalog()
        let archive = try Fixtures.data("small-7.0.state")
        let gz = try ADGWriter.write(template: template(), archive: archive, window: nil, id: "0123456789ab", macroNames: [], catalog: catalog)
        let xml = try XMLDocument(data: Gzip.decompress(gz), options: [])
        let count = try xml.nodes(forXPath: "//PluginParameterSettings").count
        XCTAssertEqual(count, WindowCompiler.defaultWindow(catalog: catalog).params.count)
        XCTAssertLessThanOrEqual(count, 128)
        XCTAssertEqual(try xml.nodes(forXPath: "//InstrumentBranchPreset/Name/@Value").first?.stringValue, "Pigments · 0123456789ab")
    }

    func testFactoryNKSFIdMatchesTheADGState() throws {
        let files = Fixtures.nksFiles
        try XCTSkipIf(files.isEmpty, "Pigments factory presets not installed")
        let catalog = try Fixtures.catalog()
        let file = try NKSFFile(url: files[10])
        let id = PigmentsID.make(archive: file.archiveData)
        let archive = try PigmentsArchive(data: file.archiveData)
        let window = WindowCompiler.compile(structure: PigmentsStructure(archive: archive, catalog: catalog), catalog: catalog)
        let gz = try ADGWriter.write(template: template(), archive: archive.serialized(), window: window, id: id, macroNames: [])
        let xml = try XMLDocument(data: Gzip.decompress(gz), options: [])
        let state = try strings(xml, "//Vst3Preset/ProcessorState").first ?? ""
        XCTAssertEqual(PigmentsID.make(archive: hexDecode(state)), id)
    }

    func testRealTemplateIfPresent() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("dist/MK3 Studio Bench Project/MK3 Pigments.adg")
        try XCTSkipIf(!FileManager.default.fileExists(atPath: url.path), "dist template not present")
        let catalog = try Fixtures.catalog()
        let archive = try Fixtures.data("small-7.0.state")
        let window = WindowCompiler.compile(structure: PigmentsStructure(archive: try PigmentsArchive(data: archive), catalog: catalog), catalog: catalog)
        let gz = try ADGWriter.write(template: Data(contentsOf: url), archive: archive, window: window, id: "abcdefabcdef", macroNames: [])
        let xml = try XMLDocument(data: Gzip.decompress(gz), options: [])
        XCTAssertEqual(try xml.nodes(forXPath: "//PluginParameterSettings").count, window.params.count)
        XCTAssertEqual(try xml.nodes(forXPath: "//Vst3Preset/StoredAllParameters/@Value").first?.stringValue, "true")
        XCTAssertEqual(hexDecode(try strings(xml, "//Vst3Preset/ProcessorState").first ?? ""), archive)
    }
}
