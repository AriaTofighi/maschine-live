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
    static func changedRegion(previous: [UInt8], pixels: [UInt8]) -> (x: Range<Int>, y: Range<Int>)? {
        precondition(previous.count == payloadBytes && pixels.count == payloadBytes)
        return previous.withUnsafeBytes { old in
            pixels.withUnsafeBytes { new in
                var left = width, right = 0, top = height, bottom = 0
                let stride = width * 2
                for y in 0..<height {
                    let a = old.baseAddress! + y * stride, b = new.baseAddress! + y * stride
                    guard memcmp(a, b, stride) != 0 else { continue }
                    top = min(top, y)
                    bottom = y + 1
                    // All rows are four-byte aligned in length, but the array base need not be.
                    var x = 0
                    while x < left {
                        if a.loadUnaligned(fromByteOffset: x * 2, as: UInt32.self) !=
                            b.loadUnaligned(fromByteOffset: x * 2, as: UInt32.self) { left = x; break }
                        x += 2
                    }
                    x = width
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

    static func transfer(display: Int, pixels565: [UInt8], x: Range<Int>, y: Range<Int>) -> Data {
        precondition(pixels565.count == payloadBytes)
        let count = x.count * y.count
        var d = Data(capacity: 28 + count * 2)
        d.append(contentsOf: [0x84, 0x00, UInt8(display & 1), 0x60, 0, 0, 0, 0])
        func put16(_ v: Int) { d.append(UInt8((v >> 8) & 0xFF)); d.append(UInt8(v & 0xFF)) }
        put16(x.lowerBound); put16(y.lowerBound); put16(x.count); put16(y.count)
        let half = count / 2
        d.append(contentsOf: [0x00, UInt8((half >> 16) & 0xFF), UInt8((half >> 8) & 0xFF), UInt8(half & 0xFF)])
        pixels565.withUnsafeBufferPointer { pixels in
            if x.count == width {
                d.append(pixels.baseAddress! + y.lowerBound * width * 2, count: count * 2)
            } else {
                for row in y {
                    d.append(pixels.baseAddress! + (row * width + x.lowerBound) * 2, count: x.count * 2)
                }
            }
        }
        d.append(contentsOf: [0x03, 0, 0, 0])   // blit
        d.append(contentsOf: [0x40, 0, 0, 0])   // end
        return d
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

    private static func convert(_ rgba: UnsafePointer<UInt8>, pixelCount: Int, bigEndian: Bool, into out: inout [UInt8]) {
        out.withUnsafeMutableBufferPointer { buf in
            // Native little-endian words hold 0xAABBGGRR on supported Macs.
            var i = 0
            while i + 8 <= pixelCount {
                let words = UnsafeRawPointer(rgba + i * 4).loadUnaligned(as: SIMD8<UInt32>.self)
                let red = (words & 0xf8) &<< 8
                let green = (words & 0xfc00) &>> 5
                let blue = (words & 0xf80000) &>> 19
                let packed = SIMD8<UInt16>(truncatingIfNeeded: red | green | blue)
                let ordered = bigEndian ? ((packed &<< 8) | (packed &>> 8)) : packed
                UnsafeMutableRawPointer(buf.baseAddress! + i * 2).storeBytes(of: ordered, as: SIMD8<UInt16>.self)
                i += 8
            }
            for i in i..<pixelCount {
                let r = Int(rgba[i * 4])
                let g = Int(rgba[i * 4 + 1])
                let b = Int(rgba[i * 4 + 2])
                let v = ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3)
                if bigEndian {
                    buf[i * 2] = UInt8((v >> 8) & 0xFF)
                    buf[i * 2 + 1] = UInt8(v & 0xFF)
                } else {
                    buf[i * 2] = UInt8(v & 0xFF)
                    buf[i * 2 + 1] = UInt8((v >> 8) & 0xFF)
                }
            }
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
        precondition(pixels.count == payloadBytes)
        precondition(canvas.width == width && canvas.height == height && canvas.bytesPerRow == width * 4,
                     "MK3DisplayProtocol: 画布必须由 makeCanvas() 创建")
        let data = canvas.data!.assumingMemoryBound(to: UInt8.self)
        convert(data, pixelCount: pixelCount, bigEndian: bigEndian, into: &pixels)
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
