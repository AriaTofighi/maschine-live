import Foundation
import CoreGraphics

/// The MK3 dual-display protocol (2 × 480 × 272, RGB565): pure packet-building functions plus
/// CoreGraphics conversion helpers.
///
/// Transfers go to USB interface 5, bulk OUT endpoint 4:
///   a 16-byte header `[0x84, 0, display, 0x60, 0,0,0,0, x,y,w,h (16-bit BE)]`
///   + the command `[0x00, half the pixel count (24-bit BE)]` + RGB565 pixels
///   + `[0x03,0,0,0]` (blit) + `[0x40,0,0,0]` (end)
public enum MK3DisplayProtocol {
    /// Pair-aligned top-down bitmap rectangle for partial display updates.
    public struct DirtyRect: Equatable {
        public let x: Range<Int>
        public let y: Range<Int>

        public init(x: Range<Int>, y: Range<Int>) {
            let left = max(0, x.lowerBound & ~1)
            let right = min(MK3DisplayProtocol.width, (x.upperBound + 1) & ~1)
            let top = max(0, y.lowerBound)
            let bottom = min(MK3DisplayProtocol.height, y.upperBound)
            self.x = left < right ? left..<right : 0..<0
            self.y = top < bottom ? top..<bottom : 0..<0
        }

        public var isEmpty: Bool { x.isEmpty || y.isEmpty }
        public var pixelCount: Int { x.count * y.count }
    }

    public static let width = 480
    public static let height = 272
    public static let pixelCount = width * height          // 130560
    public static let payloadBytes = pixelCount * 2        // 261120

    /// Builds a full-screen refresh transfer.
    ///
    /// `pixels565` is RGB565 data already in the target byte order and must be exactly
    /// `payloadBytes` bytes long.
    public static func fullFrameTransfer(display: Int, pixels565: [UInt8]) -> Data {
        transfer(display: display, pixels565: pixels565, x: 0..<width, y: 0..<height)
    }

    // Compare rows in wire order, including both bytes of each pixel. The command counts
    // pixel pairs, so expand left and right edges to an even boundary.
    static func changedRegion(previous: [UInt8], pixels: [UInt8],
                              x cols: Range<Int>? = nil, rows: Range<Int>? = nil) -> (x: Range<Int>, y: Range<Int>)? {
        precondition(previous.count == payloadBytes && pixels.count == payloadBytes)
        let colStart = cols.map { max(0, $0.lowerBound & ~1) } ?? 0
        let colEnd = cols.map { min(width, ($0.upperBound + 1) & ~1) } ?? width
        let rowRange = rows.map { max(0, $0.lowerBound)..<min(height, $0.upperBound) } ?? 0..<height
        guard colStart < colEnd, !rowRange.isEmpty else { return nil }
        return previous.withUnsafeBytes { old in
            pixels.withUnsafeBytes { new in
                var left = colEnd, right = colStart, top = height, bottom = 0
                let stride = width * 2
                let byteStart = colStart * 2
                let spanBytes = (colEnd - colStart) * 2
                for y in rowRange {
                    let a = old.baseAddress! + y * stride, b = new.baseAddress! + y * stride
                    guard memcmp(a + byteStart, b + byteStart, spanBytes) != 0 else { continue }
                    top = min(top, y)
                    bottom = y + 1
                    // All rows are four-byte aligned in length, but the array base need not be.
                    var x = colStart
                    while x < left {
                        if a.loadUnaligned(fromByteOffset: x * 2, as: UInt32.self) !=
                            b.loadUnaligned(fromByteOffset: x * 2, as: UInt32.self) { left = x; break }
                        x += 2
                    }
                    x = colEnd
                    while x > right {
                        if a.loadUnaligned(fromByteOffset: (x - 2) * 2, as: UInt32.self) !=
                            b.loadUnaligned(fromByteOffset: (x - 2) * 2, as: UInt32.self) { right = x; break }
                        x -= 2
                    }
                }
                return top < bottom ? (left..<right, top..<bottom) : nil
            }
        }
    }

    static func writeTransfer(display: Int, pixels565: [UInt8], x: Range<Int>, y: Range<Int>, into target: NSMutableData) {
        precondition(pixels565.count == payloadBytes)
        let count = x.count * y.count
        let totalBytes = 28 + count * 2
        target.length = totalBytes
        let dst = target.mutableBytes.assumingMemoryBound(to: UInt8.self)
        dst[0] = 0x84; dst[1] = 0x00; dst[2] = UInt8(display & 1); dst[3] = 0x60
        dst[4] = 0; dst[5] = 0; dst[6] = 0; dst[7] = 0
        func put16(_ offset: Int, _ v: Int) {
            dst[offset] = UInt8((v >> 8) & 0xFF)
            dst[offset + 1] = UInt8(v & 0xFF)
        }
        put16(8, x.lowerBound); put16(10, y.lowerBound); put16(12, x.count); put16(14, y.count)
        let half = count / 2
        dst[16] = 0x00
        dst[17] = UInt8((half >> 16) & 0xFF)
        dst[18] = UInt8((half >> 8) & 0xFF)
        dst[19] = UInt8(half & 0xFF)
        var cursor = dst + 20
        pixels565.withUnsafeBufferPointer { pixels in
            let src = pixels.baseAddress!
            if x.count == width {
                let bytes = count * 2
                memcpy(cursor, src + y.lowerBound * width * 2, bytes)
                cursor += bytes
            } else {
                let rowBytes = x.count * 2
                for row in y {
                    memcpy(cursor, src + (row * width + x.lowerBound) * 2, rowBytes)
                    cursor += rowBytes
                }
            }
        }
        cursor[0] = 0x03; cursor[1] = 0; cursor[2] = 0; cursor[3] = 0
        cursor[4] = 0x40; cursor[5] = 0; cursor[6] = 0; cursor[7] = 0
    }

    static func transfer(display: Int, pixels565: [UInt8], x: Range<Int>, y: Range<Int>) -> Data {
        let buffer = NSMutableData(capacity: 28 + x.count * y.count * 2) ?? NSMutableData()
        writeTransfer(display: display, pixels565: pixels565, x: x, y: y, into: buffer)
        return buffer as Data
    }

    /// Converts RGBA8888 pixels to an RGB565 byte stream.
    ///
    /// `bigEndian` puts the high byte first. Big-endian is the default on real hardware; if colors
    /// look scrambled, switch to the other order.
    public static func rgba8888ToRGB565(_ rgba: UnsafePointer<UInt8>, pixelCount: Int, bigEndian: Bool) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: pixelCount * 2)
        convert(rgba, pixelCount: pixelCount, bigEndian: bigEndian, into: &out)
        return out
    }

    private static func convertSpan(_ rgba: UnsafePointer<UInt8>, pixelCount: Int, bigEndian: Bool,
                                    destBase: UnsafeMutablePointer<UInt8>) {
        // Native little-endian words hold 0xAABBGGRR on supported Macs.
        var i = 0
        while i + 8 <= pixelCount {
            let words = UnsafeRawPointer(rgba + i * 4).loadUnaligned(as: SIMD8<UInt32>.self)
            let red = (words & 0xf8) &<< 8
            let green = (words & 0xfc00) &>> 5
            let blue = (words & 0xf80000) &>> 19
            let packed = SIMD8<UInt16>(truncatingIfNeeded: red | green | blue)
            let ordered = bigEndian ? ((packed &<< 8) | (packed &>> 8)) : packed
            UnsafeMutableRawPointer(destBase + i * 2).storeBytes(of: ordered, as: SIMD8<UInt16>.self)
            i += 8
        }
        while i < pixelCount {
            let r = Int(rgba[i * 4])
            let g = Int(rgba[i * 4 + 1])
            let b = Int(rgba[i * 4 + 2])
            let v = ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)
            if bigEndian {
                destBase[i * 2] = UInt8((v >> 8) & 0xFF)
                destBase[i * 2 + 1] = UInt8(v & 0xFF)
            } else {
                destBase[i * 2] = UInt8(v & 0xFF)
                destBase[i * 2 + 1] = UInt8((v >> 8) & 0xFF)
            }
            i += 1
        }
    }

    private static func convert(_ rgba: UnsafePointer<UInt8>, pixelCount: Int, bigEndian: Bool,
                                into out: inout [UInt8], destinationPixelOffset: Int = 0) {
        out.withUnsafeMutableBufferPointer { buf in
            convertSpan(rgba, pixelCount: pixelCount, bigEndian: bigEndian,
                        destBase: buf.baseAddress! + destinationPixelOffset * 2)
        }
    }

    // MARK: CoreGraphics helpers

    /// Creates a 480×272 sRGB RGBA8 canvas in CoreGraphics coordinates (origin at the bottom left).
    ///
    /// Antialiasing and font smoothing are off by default, which suits pixel-style graphics; turn
    /// them on if you need smooth rendering.
    public static func makeCanvas(antialias: Bool = false) -> CGContext {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                            bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setShouldAntialias(antialias)
        ctx.setAllowsAntialiasing(antialias)
        ctx.setShouldSmoothFonts(antialias)
        ctx.setAllowsFontSmoothing(antialias)
        ctx.interpolationQuality = antialias ? .default : .none
        return ctx
    }

    /// Reads the RGB565 pixel stream from a canvas created by `makeCanvas()`.
    public static func rgb565(from canvas: CGContext, bigEndian: Bool = true) -> [UInt8] {
        var pixels = [UInt8](repeating: 0, count: payloadBytes)
        rgb565(from: canvas, bigEndian: bigEndian, into: &pixels)
        return pixels
    }

    public static func rgb565(from canvas: CGContext, bigEndian: Bool = true, into pixels: inout [UInt8]) {
        rgb565(from: canvas, rows: 0..<height, bigEndian: bigEndian, into: &pixels)
    }

    /// Converts only `rows` (in top-down bitmap buffer order) from `canvas` into `pixels`.
    public static func rgb565(from canvas: CGContext, rows: Range<Int>, bigEndian: Bool = true, into pixels: inout [UInt8]) {
        precondition(pixels.count == payloadBytes)
        precondition(canvas.width == width && canvas.height == height && canvas.bytesPerRow == width * 4,
                     "MK3DisplayProtocol: 画布必须由 makeCanvas() 创建")
        let clamped = max(0, rows.lowerBound)..<min(height, rows.upperBound)
        guard !clamped.isEmpty else { return }
        let startPixel = clamped.lowerBound * width
        let count = clamped.count * width
        let data = canvas.data!.assumingMemoryBound(to: UInt8.self) + startPixel * 4
        convert(data, pixelCount: count, bigEndian: bigEndian, into: &pixels, destinationPixelOffset: startPixel)
    }

    /// Converts only `rect` (in top-down bitmap buffer order) from `canvas` into `pixels`.
    public static func rgb565(from canvas: CGContext, rect: DirtyRect, bigEndian: Bool = true, into pixels: inout [UInt8]) {
        guard !rect.isEmpty else { return }
        if rect.x.lowerBound == 0 && rect.x.upperBound == width {
            rgb565(from: canvas, rows: rect.y, bigEndian: bigEndian, into: &pixels)
            return
        }
        precondition(pixels.count == payloadBytes)
        precondition(canvas.width == width && canvas.height == height && canvas.bytesPerRow == width * 4,
                     "MK3DisplayProtocol: 画布必须由 makeCanvas() 创建")
        let baseRgba = canvas.data!.assumingMemoryBound(to: UInt8.self)
        let colStart = rect.x.lowerBound
        let colCount = rect.x.count
        pixels.withUnsafeMutableBufferPointer { buf in
            let destBase = buf.baseAddress!
            for y in rect.y {
                let startPixel = y * width + colStart
                convertSpan(baseRgba + startPixel * 4, pixelCount: colCount, bigEndian: bigEndian,
                            destBase: destBase + startPixel * 2)
            }
        }
    }

    /// Converts any `CGImage` to 480×272 RGB565, stretching it to fill the screen.
    ///
    /// `antialias` controls the scaling interpolation.
    public static func rgb565(from image: CGImage, bigEndian: Bool = true, antialias: Bool = true) -> [UInt8] {
        let ctx = makeCanvas(antialias: antialias)
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return rgb565(from: ctx, bigEndian: bigEndian)
    }

    /// Draws on a new canvas with a closure and returns the result as RGB565.
    public static func rgb565(bigEndian: Bool = true, antialias: Bool = false,
                              draw: (CGContext) -> Void) -> [UInt8] {
        let ctx = makeCanvas(antialias: antialias)
        draw(ctx)
        return rgb565(from: ctx, bigEndian: bigEndian)
    }
}
