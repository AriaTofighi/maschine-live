import AppKit
import MK3Kit
import PadKit
import PanelKit
import XCTest
@testable import ControlLink
@testable import MK3LiveHost

final class ButtonGuideTests: XCTestCase {
    func testControllerMenuUsesSingleDigitPageShortcuts() throws {
        let app = NSApplication.shared
        let windowsMenu = app.windowsMenu, helpMenu = app.helpMenu
        defer {
            app.windowsMenu = windowsMenu
            app.helpMenu = helpMenu
        }
        let host = MK3LiveHost.Host()
        let menu = try XCTUnwrap(host.mainMenu().item(withTitle: "Controller")?.submenu)
        let keys = Array("1234567890")
        for (i, mode) in ShortcutProfile.modes.enumerated() {
            let item = try XCTUnwrap(menu.item(withTitle: mode))
            XCTAssertEqual(item.tag, i)
            XCTAssertEqual(item.keyEquivalent, keys.indices.contains(i) ? String(keys[i]) : "")
            XCTAssertEqual(item.keyEquivalentModifierMask, .command)
        }
    }

    func testEveryPageHasAFullLegendThatFitsBothDisplays() {
        for page in ShortcutProfile.modes {
            let legend = ButtonGuide.legend(page: page)
            XCTAssertGreaterThan(legend.count, 15, page)
            XCTAssertLessThanOrEqual(legend.count, 22, page)
            XCTAssertFalse(legend.contains { $0.action.isEmpty || $0.action == "—" }, page)
        }
    }

    func testLegendLeadsWithShiftActions() {
        let rec = ButtonGuide.legend(page: "Drum").first { $0.button == "REC" }
        XCTAssertEqual(rec?.action.hasPrefix("⇧ Capture MIDI"), true)
    }

    func testArrangementLegendTalksAboutTheLoopBrace() {
        let pattern = ButtonGuide.legend(page: "Drum", arranger: true).first { $0.button == "PATTERN" }
        XCTAssertEqual(pattern?.action, "New clip · ⇧ Pin loop controls · D1–D8 loop length, punch, layer · Knobs 1–4 move the loop (⇧ by beats) · encoder slides it · ◀ ▶ section · push: fit clip")
        let session = ButtonGuide.legend(page: "Drum").first { $0.button == "PATTERN" }
        XCTAssertEqual(session?.action, "New clip · ⇧ Pin record length")
    }

    func testTooltipsFollowThePage() {
        XCTAssertEqual(ButtonGuide.tooltip(for: .button(.arrowLeft), page: "Keys")?.hasPrefix("Octave"), true)
        XCTAssertEqual(ButtonGuide.tooltip(for: .button(.arrowLeft), page: "Mixer")?.hasPrefix("Previous or next 8"), true)
        XCTAssertEqual(ButtonGuide.tooltip(for: .button(.pattern), page: "Drum", arranger: true)?.hasPrefix("New clip · ⇧ Pin loop controls · D1–D8 loop"), true)
        XCTAssertEqual(ButtonGuide.tooltip(for: .button(.pattern), page: "Session", arranger: true)?.hasPrefix("New clip"), true)
        XCTAssertEqual(ButtonGuide.tooltip(for: .button(.events), page: "Drum", arranger: true), "Edit clip · ⇧ Pin grid and strength")
        XCTAssertNil(ButtonGuide.tooltip(for: .button(.d1), page: "Drum"))
        XCTAssertNil(ButtonGuide.tooltip(for: .button(.navPush), page: "Drum"))
    }

    func testControlsAppearOnlyOnce() {
        var seen = Set<HardwareControl>()
        for entry in ButtonGuide.entries {
            for control in entry.controls {
                XCTAssertTrue(seen.insert(control).inserted, "\(control.key) is listed twice")
            }
        }
    }

    func testReadmeListsEveryPage() throws {
        let readme = repositoryRoot
            .appendingPathComponent("README.md")
        let text = try String(contentsOf: readme, encoding: .utf8)
        for page in ShortcutProfile.modes {
            XCTAssertTrue(text.contains("| \(page) |"), "README is missing the \(page) page")
        }
    }

    func testLoopLabels() {
        XCTAssertEqual(Take(state: "recording", pos: 5, length: 8, bar: 4).label, "REC · bar 2 / 2")
        XCTAssertEqual(Take(state: "waiting", pos: 0, length: 8, bar: 4).label, "REC · waiting")
    }
}
