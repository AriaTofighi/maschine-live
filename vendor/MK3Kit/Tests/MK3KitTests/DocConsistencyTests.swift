import XCTest
@testable import MK3Kit

/// The button tables in both Protocol.md files (English DocC article and zh-CN mirror) are generated
/// by `python3 Scripts/docs.py tables`. These tests fail when a table drifts from `MK3Button`.
final class DocConsistencyTests: XCTestCase {
    private static let packageRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()   // MK3KitTests
        .deletingLastPathComponent()   // Tests
        .deletingLastPathComponent()   // package root

    func testEnglishProtocolTableMatchesMK3Button() throws {
        try assertTable(at: "Sources/MK3Kit/MK3Kit.docc/Protocol.md", white: "white", indexed: "indexed", labelIsName: false)
    }

    func testChineseProtocolTableMatchesMK3Button() throws {
        try assertTable(at: "Documentation/zh-CN/Protocol.md", white: "白光", indexed: "索引色", labelIsName: true)
    }

    // MARK: -

    /// Parses `| `ident` | rawValue | byte.bit | label | LED |` rows between the generated-table markers.
    private func tableRows(at relativePath: String) throws -> [String: [String]] {
        let url = Self.packageRoot.appendingPathComponent(relativePath)
        let text = try String(contentsOf: url, encoding: .utf8)
        guard let begin = text.range(of: "<!-- BEGIN GENERATED: button-table"),
              let end = text.range(of: "<!-- END GENERATED: button-table -->"),
              begin.upperBound <= end.lowerBound else {
            XCTFail("\(relativePath): generated table markers are missing")
            return [:]
        }
        var rows: [String: [String]] = [:]
        for line in text[begin.upperBound..<end.lowerBound].split(separator: "\n") {
            let cells = line.split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard cells.count == 7, cells[1].hasPrefix("`"), cells[1].hasSuffix("`") else { continue }
            rows[String(cells[1].dropFirst().dropLast())] = Array(cells[2...5])
        }
        return rows
    }

    private func assertTable(at path: String, white: String, indexed: String, labelIsName: Bool) throws {
        let rows = try tableRows(at: path)
        XCTAssertEqual(rows.count, MK3Button.allCases.count, "\(path): one row per MK3Button case")
        for button in MK3Button.allCases {
            guard let row = rows[button.identifier] else {
                XCTFail("\(path): no row for \(button.identifier)")
                continue
            }
            XCTAssertEqual(row[0], String(button.rawValue), "\(path): rawValue of \(button.identifier)")
            XCTAssertEqual(row[1], "\(button.rawValue / 8 + 1).\(button.rawValue % 8)", "\(path): byte.bit of \(button.identifier)")
            if labelIsName {
                XCTAssertEqual(row[2], button.name, "\(path): label of \(button.identifier)")
            } else {
                XCTAssertFalse(row[2].isEmpty, "\(path): label of \(button.identifier)")
            }
            let led: String
            if let address = button.whiteLEDAddr {
                led = "\(white) @\(address)"
            } else if let address = button.indexedLEDAddr {
                led = "\(indexed) @\(address)"
            } else {
                led = "—"
            }
            XCTAssertEqual(row[3], led, "\(path): LED of \(button.identifier)")
        }
    }
}
