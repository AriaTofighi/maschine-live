import CoreText
import Foundation
import MK3Kit

/// Content of one panel. The desktop preview and USB encoding share a canvas.
public enum PanelFace: Equatable {
    case waiting(String)
    case track(name: String, tempo: Double)
    case transport(playing: Bool, volume: String)
    case marker(panel: Int, frame: Int)

    public func render() -> CGContext {
        let canvas = MK3DisplayProtocol.makeCanvas(antialias: true)
        let bounds = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        canvas.setFillColor(gray: 0.07, alpha: 1)
        canvas.fill(bounds)
        func draw(_ text: String, size: CGFloat, y: CGFloat, gray: CGFloat, x: CGFloat = 24, width: CGFloat = 432) {
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("Helvetica" as CFString, size, nil),
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: gray, alpha: 1)
            ]
            func line(_ string: String) -> CTLine {
                CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
            }
            let original = line(text)
            let fitted = CTLineCreateTruncatedLine(original, width, .end, line("…")) ?? original
            canvas.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(fitted, canvas)
        }
        let label: String
        let value: String
        let detail: String
        switch self {
        case .waiting(let status):
            (label, value, detail) = ("LIVE", status, "")
        case let .track(name, tempo):
            (label, value, detail) = ("SELECTED TRACK", name, String(format: "%.1f BPM", tempo))
        case let .transport(playing, volume):
            (label, value, detail) = ("TRANSPORT", playing ? "Playing" : "Stopped", "Track volume   " + volume)
        case let .marker(panel, frame):
            canvas.setFillColor(red: panel == 0 ? 0.4 : 0, green: 0.1, blue: panel == 1 ? 0.5 : 0, alpha: 1)
            canvas.fill(bounds)
            canvas.setFillColor(gray: 1, alpha: 1)
            canvas.fill(CGRect(x: (frame * (panel + 1) * 20) % 460, y: 0, width: 16, height: 272))
            return canvas
        }
        draw(label, size: 19, y: 216, gray: 0.76)
        draw(value, size: 42, y: 132, gray: 1)
        draw(detail, size: 29, y: 42, gray: 0.9)
        return canvas
    }
}
