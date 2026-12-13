import XCTest
import CoreGraphics
@testable import MK3Kit

final class DisplayProtocolTests: XCTestCase {
    func testVectorConversionWithTailAndUnalignedSource() {
        let rgba = (0..<77).map { UInt8(truncatingIfNeeded: $0 * 97) }
        for bigEndian in [true, false] {
            var expected = [UInt8]()
            for i in 0..<19 {
                let base = 1 + i * 4
                let r = UInt16(rgba[base] >> 3), g = UInt16(rgba[base + 1] >> 2), b = UInt16(rgba[base + 2] >> 3)
                let pixel = r << 11 | g << 5 | b
                let hi = UInt8(pixel >> 8), lo = UInt8(truncatingIfNeeded: pixel)
                expected += bigEndian ? [hi, lo] : [lo, hi]
            }
            let result = rgba.withUnsafeBufferPointer {
                MK3DisplayProtocol.rgba8888ToRGB565($0.baseAddress! + 1, pixelCount: 19, bigEndian: bigEndian)
            }
            XCTAssertEqual(result, expected)
        }
    }

    func testAsymmetricRegionPreservesRowOrderAndPixelPairs() throws {
        let old = [UInt8](repeating: 0, count: MK3DisplayProtocol.payloadBytes)
        XCTAssertNil(MK3DisplayProtocol.changedRegion(previous: old, pixels: old))
        var new = old
        new[(17 * 480 + 475) * 2] = 0x12
        new[(19 * 480 + 479) * 2 + 1] = 0x34
        let r = try XCTUnwrap(MK3DisplayProtocol.changedRegion(previous: old, pixels: new))
        XCTAssertEqual(r.x, 474..<480)
        XCTAssertEqual(r.y, 17..<20)
        let packet = MK3DisplayProtocol.transfer(display: 1, pixels565: new, x: r.x, y: r.y)
        XCTAssertEqual(Array(packet[8..<20]), [1,218, 0,17, 0,6, 0,3, 0,0,0,9])
        XCTAssertEqual(packet.count, 28 + 36)
        XCTAssertEqual(packet[22], 0x12)
        XCTAssertEqual(packet[55], 0x34)
    }

    func testRGB565Conversion() {
        let red: [UInt8] = [0xFF, 0, 0, 0xFF]
        let be = red.withUnsafeBufferPointer { MK3DisplayProtocol.rgba8888ToRGB565($0.baseAddress!, pixelCount: 1, bigEndian: true) }
        let le = red.withUnsafeBufferPointer { MK3DisplayProtocol.rgba8888ToRGB565($0.baseAddress!, pixelCount: 1, bigEndian: false) }
        XCTAssertEqual(be, [0xF8, 0x00])
        XCTAssertEqual(le, [0x00, 0xF8])
        let green: [UInt8] = [0, 0xFF, 0, 0xFF]
        let g = green.withUnsafeBufferPointer { MK3DisplayProtocol.rgba8888ToRGB565($0.baseAddress!, pixelCount: 1, bigEndian: true) }
        XCTAssertEqual(g, [0x07, 0xE0])
        let blue: [UInt8] = [0, 0, 0xFF, 0xFF]
        let b = blue.withUnsafeBufferPointer { MK3DisplayProtocol.rgba8888ToRGB565($0.baseAddress!, pixelCount: 1, bigEndian: true) }
        XCTAssertEqual(b, [0x00, 0x1F])
    }

    func testFullFramePacketLayout() {
        let pixels = [UInt8](repeating: 0xAB, count: MK3DisplayProtocol.payloadBytes)
        let packet = MK3DisplayProtocol.fullFrameTransfer(display: 1, pixels565: pixels)
        XCTAssertEqual(packet.count, 16 + 4 + MK3DisplayProtocol.payloadBytes + 8)
        XCTAssertEqual(Array(packet.prefix(8)), [0x84, 0x00, 0x01, 0x60, 0, 0, 0, 0])
        XCTAssertEqual(Array(packet[8..<16]), [0, 0, 0, 0, 0x01, 0xE0, 0x01, 0x10], "x=0 y=0 w=480 h=272")
        XCTAssertEqual(Array(packet[16..<20]), [0x00, 0x00, 0xFF, 0x00], "half the pixel count: 65280 = 0x00FF00")
        XCTAssertEqual(packet[20], 0xAB)
        XCTAssertEqual(Array(packet.suffix(8)), [0x03, 0, 0, 0, 0x40, 0, 0, 0])
        let left = MK3DisplayProtocol.fullFrameTransfer(display: 0, pixels565: pixels)
        XCTAssertEqual(left[2], 0)
    }

    func testCanvasRoundTrip() {
        let px = MK3DisplayProtocol.rgb565(bigEndian: true) { ctx in
            ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 272))
        }
        XCTAssertEqual(px.count, MK3DisplayProtocol.payloadBytes)
        XCTAssertEqual(px[0], 0xF8)
        XCTAssertEqual(px[1], 0x00)
        XCTAssertEqual(px[px.count - 2], 0xF8)
    }

    func testCGImageConversion() {
        let canvas = MK3DisplayProtocol.makeCanvas()
        canvas.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 480, height: 272))
        let img = canvas.makeImage()!
        let px = MK3DisplayProtocol.rgb565(from: img, bigEndian: false)
        XCTAssertEqual(px.count, MK3DisplayProtocol.payloadBytes)
        XCTAssertEqual(px[0], 0x1F)
        XCTAssertEqual(px[1], 0x00)
    }

    func testPartialRowConversionAndReusedTransferBuffer() throws {
        let canvas = MK3DisplayProtocol.makeCanvas()
        canvas.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 480, height: 272))
        var pixels = MK3DisplayProtocol.rgb565(from: canvas)
        let before = pixels
        canvas.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        // CoreGraphics y=220..<272 corresponds to top-down bitmap rows 0..<52.
        canvas.fill(CGRect(x: 10, y: 220, width: 100, height: 52))
        MK3DisplayProtocol.rgb565(from: canvas, rows: 0..<52, into: &pixels)
        XCTAssertEqual(pixels, MK3DisplayProtocol.rgb565(from: canvas))
        let region = try XCTUnwrap(MK3DisplayProtocol.changedRegion(previous: before, pixels: pixels, rows: 0..<52))
        XCTAssertEqual(region.x, 10..<110)
        XCTAssertEqual(region.y, 0..<52)
        let scratch = NSMutableData(capacity: 28 + MK3DisplayProtocol.payloadBytes)!
        MK3DisplayProtocol.writeTransfer(display: 1, pixels565: pixels, x: region.x, y: region.y, into: scratch)
        XCTAssertEqual(scratch as Data, MK3DisplayProtocol.transfer(display: 1, pixels565: pixels, x: region.x, y: region.y))
        // Reuse the same buffer for a smaller transfer and confirm length and bytes match.
        MK3DisplayProtocol.writeTransfer(display: 0, pixels565: pixels, x: 0..<4, y: 0..<2, into: scratch)
        XCTAssertEqual(scratch as Data, MK3DisplayProtocol.transfer(display: 0, pixels565: pixels, x: 0..<4, y: 0..<2))
    }

    func testPartialRectConversionMatchesFullConversion() {
        let canvas = MK3DisplayProtocol.makeCanvas()
        canvas.setFillColor(red: 0.1, green: 0.2, blue: 0.3, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: 480, height: 272))
        for bigEndian in [true, false] {
            var pixels = MK3DisplayProtocol.rgb565(from: canvas, bigEndian: bigEndian)
            // Draw a narrow 2px vertical strip (playhead) and a wider 18px box (SIMD + tail).
            canvas.setFillColor(red: 0.25, green: 0.85, blue: 0.43, alpha: 1)
            canvas.fill(CGRect(x: 101, y: 30, width: 2, height: 180))
            canvas.setFillColor(red: 0.9, green: 0.3, blue: 0.2, alpha: 1)
            canvas.fill(CGRect(x: 240, y: 80, width: 18, height: 40))
            MK3DisplayProtocol.rgb565(from: canvas,
                                      rect: MK3DisplayProtocol.DirtyRect(x: 101..<103, y: 62..<242),
                                      bigEndian: bigEndian, into: &pixels)
            MK3DisplayProtocol.rgb565(from: canvas,
                                      rect: MK3DisplayProtocol.DirtyRect(x: 240..<258, y: 152..<192),
                                      bigEndian: bigEndian, into: &pixels)
            XCTAssertEqual(pixels, MK3DisplayProtocol.rgb565(from: canvas, bigEndian: bigEndian))
        }
    }
}
