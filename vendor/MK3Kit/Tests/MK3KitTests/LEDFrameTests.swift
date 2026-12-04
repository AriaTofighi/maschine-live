import XCTest
@testable import MK3Kit

final class LEDFrameTests: XCTestCase {
    func testPayloadSizesAndReportPrefix() {
        let f = MK3LEDFrame()
        XCTAssertEqual(f.buttons.count, 62)
        XCTAssertEqual(f.padsStrip.count, 41)
        XCTAssertEqual(f.report80.count, 63)
        XCTAssertEqual(f.report81.count, 42)
        XCTAssertEqual(f.report80[0], 0x80)
        XCTAssertEqual(f.report81[0], 0x81)
        XCTAssertEqual(f, .off)
    }

    func testIndexedEncoding() {
        XCTAssertEqual(MK3LEDFrame.indexed(15, 2), 62)
        XCTAssertEqual(MK3LEDFrame.indexed(.magenta, .bright), 62)
        XCTAssertEqual(MK3LEDFrame.indexed(.white, .flash), 71)
        XCTAssertEqual(MK3LEDFrame.indexed(99, 9), 71, "out-of-range values are clamped")
        XCTAssertEqual(MK3ColorGroup.allCases.count, 18)
        XCTAssertEqual(MK3ColorGroup.white.rawValue, 17)
    }

    func testPadAndStripLayout() {
        var f = MK3LEDFrame()
        f.setPad(0, colorGroup: 15, brightness: 2)
        XCTAssertEqual(f.padsStrip[25], 62)
        f.setPad(15, color: .green, brightness: .flash)
        XCTAssertEqual(f.padsStrip[40], 7 * 4 + 3)
        f.setStripLED(0, colorGroup: 9, brightness: 3)
        XCTAssertEqual(f.padsStrip[0], 39)
        f.setStripLED(24, color: .white, brightness: .dim)
        XCTAssertEqual(f.padsStrip[24], 68)
        f.setPad(16, colorGroup: 1, brightness: 1)      // out of range: ignored
        f.setStripLED(25, colorGroup: 1, brightness: 1)
        XCTAssertEqual(f.padsStrip.filter { $0 != 0 }.count, 4)
    }

    func testButtonAddresses() {
        var f = MK3LEDFrame()
        f.setWhiteButton(.play, brightness: 40)
        XCTAssertEqual(f.buttons[41], 40, "PLAY white LED address 42 → payload[41]")
        f.setWhiteButton(.stop, brightness: 200)
        XCTAssertEqual(f.buttons[43], 63, "white brightness clamped to 63")
        f.setIndexedButton(.g1, colorGroup: 7, brightness: 3)
        XCTAssertEqual(f.buttons[29], 31, "GROUP A indexed-color address 30 → payload[29]")
        f.setIndexedButton(.navDown, color: .cyan, brightness: .bright)
        XCTAssertEqual(f.buttons[61], 9 * 4 + 2)
        // LED kind mismatch → ignored
        f.setWhiteButton(.g2, brightness: 63)
        XCTAssertEqual(f.buttons[30], 0)
        f.setIndexedButton(.play, colorGroup: 1, brightness: 3)
        XCTAssertEqual(f.buttons[41], 40)
    }

    func testSetButtonAutoKind() {
        var f = MK3LEDFrame()
        f.setButton(.play, color: .red, brightness: .flash)
        XCTAssertEqual(f.buttons[41], 63)
        f.setButton(.g8, color: .red, brightness: .flash)
        XCTAssertEqual(f.buttons[36], 1 * 4 + 3)
        f.setButton(.mixer, color: .red, brightness: .flash)   // no LED
        XCTAssertEqual(f.buttons.filter { $0 != 0 }.count, 2)
    }

    func testAllLEDAddressesUniqueAndInRange() {
        var seen = Set<Int>()
        for b in MK3Button.allCases {
            if let a = b.whiteLEDAddr {
                XCTAssertTrue((1...62).contains(a))
                XCTAssertTrue(seen.insert(a).inserted, "duplicate white LED address \(a)")
            }
            if let a = b.indexedLEDAddr {
                XCTAssertTrue((1...62).contains(a))
                XCTAssertTrue(seen.insert(a).inserted, "duplicate indexed LED address \(a)")
            }
            XCTAssertFalse(b.whiteLEDAddr != nil && b.indexedLEDAddr != nil)
        }
    }

    func testFillHelpers() {
        var f = MK3LEDFrame()
        f.setAllPads(color: .blue, brightness: .bright)
        f.setAllStrip(color: .white, brightness: .dim)
        XCTAssertTrue(f.padsStrip[25..<41].allSatisfy { $0 == 11 * 4 + 2 })
        XCTAssertTrue(f.padsStrip[0..<25].allSatisfy { $0 == 68 })
    }
}
