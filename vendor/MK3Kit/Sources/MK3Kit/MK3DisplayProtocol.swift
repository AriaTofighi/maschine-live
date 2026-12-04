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
        precondition(pixels565.count == payloadBytes, "MK3DisplayProtocol: 像素数据必须为 \(payloadBytes) 字节")
        var d = Data(capacity: 16 + 4 + payloadBytes + 8)
        d.append(contentsOf: [0x84, 0x00, UInt8(display & 1), 0x60, 0, 0, 0, 0])
        func put16(_ v: Int) { d.append(UInt8((v >> 8) & 0xFF)); d.append(UInt8(v & 0xFF)) }
        put16(0); put16(0); put16(width); put16(height)
        let half = pixelCount / 2
        d.append(contentsOf: [0x00, UInt8((half >> 16) & 0xFF), UInt8((half >> 8) & 0xFF), UInt8(half & 0xFF)])
        d.append(contentsOf: pixels565)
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
            for i in 0..<pixelCount {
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
