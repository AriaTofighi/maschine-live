// Draws the app icon. Usage: swift scripts/make-icon.swift mac/AppIcon.icns
import AppKit
import CoreGraphics

let size: CGFloat = 1024
let body = CGRect(x: 100, y: 100, width: 824, height: 824)
let space = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 255) / 255, green: CGFloat((hex >> 8) & 255) / 255,
            blue: CGFloat(hex & 255) / 255, alpha: alpha)
}

func rounded(_ rect: CGRect, _ radius: CGFloat) -> CGPath {
    CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
}

func gradient(_ ctx: CGContext, _ path: CGPath, _ top: CGColor, _ bottom: CGColor) {
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let box = path.boundingBox
    let fill = CGGradient(colorsSpace: space, colors: [bottom, top] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(fill, start: CGPoint(x: box.midX, y: box.minY), end: CGPoint(x: box.midX, y: box.maxY), options: [])
    ctx.restoreGState()
}

func draw(_ ctx: CGContext) {
    // Body with the standard soft drop shadow and a hairline rim.
    let shape = rounded(body, 186)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -12), blur: 28, color: color(0x000000, 0.35))
    ctx.addPath(shape)
    ctx.setFillColor(color(0x111113))
    ctx.fillPath()
    ctx.restoreGState()
    gradient(ctx, shape, color(0x2C2C31), color(0x111113))
    ctx.addPath(rounded(body.insetBy(dx: 1.5, dy: 1.5), 185))
    ctx.setStrokeColor(color(0xFFFFFF, 0.08))
    ctx.setLineWidth(3)
    ctx.strokePath()

    // A 4 × 4 pad grid with the bottom-left pad lit.
    let area: CGFloat = 520
    let gap = area * 0.075
    let cell = (area - gap * 3) / 4
    let origin = (size - area) / 2
    for row in 0..<4 {
        for col in 0..<4 {
            let rect = CGRect(x: origin + CGFloat(col) * (cell + gap), y: origin + CGFloat(row) * (cell + gap),
                              width: cell, height: cell)
            let pad = rounded(rect, cell * 0.2)
            if row == 0 && col == 0 {
                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: 40, color: color(0xFF6A1F, 0.85))
                ctx.addPath(pad)
                ctx.setFillColor(color(0xFF6A1F))
                ctx.fillPath()
                ctx.restoreGState()
                gradient(ctx, pad, color(0xFF9A45), color(0xFF6A1F))
            } else {
                gradient(ctx, pad, color(0x3A3A41), color(0x2A2A2F))
            }
        }
    }
}

func png(pixels: Int) -> Data {
    let ctx = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.scaleBy(x: CGFloat(pixels) / size, y: CGFloat(pixels) / size)
    draw(ctx)
    return NSBitmapImageRep(cgImage: ctx.makeImage()!).representation(using: .png, properties: [:])!
}

guard CommandLine.arguments.count == 2 else {
    FileHandle.standardError.write("usage: swift scripts/make-icon.swift <output.icns>\n".data(using: .utf8)!)
    exit(2)
}
let output = URL(fileURLWithPath: CommandLine.arguments[1])
let iconset = FileManager.default.temporaryDirectory.appendingPathComponent("AppIcon-\(UUID().uuidString).iconset")
try FileManager.default.createDirectory(at: iconset, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: iconset) }
for points in [16, 32, 128, 256, 512] {
    try png(pixels: points).write(to: iconset.appendingPathComponent("icon_\(points)x\(points).png"))
    try png(pixels: points * 2).write(to: iconset.appendingPathComponent("icon_\(points)x\(points)@2x.png"))
}
let iconutil = Process()
iconutil.executableURL = URL(fileURLWithPath: "/usr/bin/iconutil")
iconutil.arguments = ["-c", "icns", iconset.path, "-o", output.path]
try iconutil.run()
iconutil.waitUntilExit()
exit(iconutil.terminationStatus)
