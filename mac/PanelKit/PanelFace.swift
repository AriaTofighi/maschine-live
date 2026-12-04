import CoreText
import Foundation
import MK3Kit
import PadKit

/// Content of one panel. The desktop preview and USB encoding share a canvas.
public enum PanelFace: Equatable {
    case waiting(String)
    case track(name: String, tempo: Double)
    case transport(playing: Bool, volume: String)
    case controls(ControlPage, panel: Int)
    case drums(DrumLayout)
    case drumDetail(pad: DrumLayout.Pad?, editTrack: String, tempo: Double, playing: Bool, volume: String, recordTarget: String)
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
        case let .controls(page, panel):
            draw(page.title ?? page.mode, size: 23, y: 238, gray: 1, x: 12)
            if let pads = page.pads, pads.count == 16 {
                for row in 0..<4 {
                    for col in 0..<2 {
                        let column = panel * 2 + col
                        let index = row * 4 + column
                        let x = CGFloat(12 + col * 232)
                        let y = CGFloat(165 - row * 44)
                        if row == 0, let columns = page.columns, column < columns.count {
                            draw(columns[column], size: 16, y: 203, gray: 0.78, x: x, width: 221)
                        }
                        let state = page.lights?[index] ?? ""
                        let prefix = ["playing": "▶ ", "queued": "… ", "record": "● ", "root": "◆ "][state] ?? ""
                        draw(prefix + pads[index], size: 21, y: y, gray: state == "empty" || state == "off" ? 0.48 : 1,
                             x: x, width: 221)
                    }
                }
            }
            for (offset, row) in (page.rows ?? []).dropFirst(panel * 4).prefix(4).enumerated() {
                let y = CGFloat(184 - offset * 46)
                draw((row.selected == true ? "› " : "") + row.label, size: 20, y: y, gray: 1, x: 14, width: 245)
                draw(row.value, size: 19, y: y, gray: 0.86, x: 265, width: 202)
                if let level = row.meter, level > 0 {
                    canvas.setFillColor(red: 0.3, green: 0.8, blue: 0.5, alpha: 1)
                    canvas.fill(CGRect(x: 15, y: y - 7, width: CGFloat(min(level, 8) * 22), height: 3))
                }
            }
            draw(page.footer ?? "", size: 14, y: 12, gray: 0.8, x: 12, width: 456)
            return canvas
        case let .drums(layout):
            draw(layout.target, size: 23, y: 237, gray: 1, x: 8)
            for (index, pad) in layout.pads.prefix(16).enumerated() {
                let x = CGFloat((index % 4) * 120 + 3)
                let y = CGFloat((index / 4) * 57 + 3)
                let box = CGRect(x: x, y: y, width: 114, height: 52)
                canvas.setFillColor(gray: pad.occupied ? 0.19 : 0.1, alpha: 1)
                canvas.fill(box)
                if pad.selected {
                    canvas.setStrokeColor(gray: 1, alpha: 1)
                    canvas.stroke(box.insetBy(dx: 1, dy: 1), width: 2)
                }
                if pad.occupied {
                    let rgb = pad.color
                    canvas.setFillColor(red: CGFloat((rgb >> 16) & 255) / 255,
                                        green: CGFloat((rgb >> 8) & 255) / 255,
                                        blue: CGFloat(rgb & 255) / 255, alpha: 1)
                    canvas.fill(CGRect(x: x + 4, y: y + 4, width: 4, height: 44))
                }
                let flags = (pad.muted ? "  M" : "") + (pad.solo ? "  S" : "")
                draw("\(index + 1) · \(pad.note)" + flags, size: 14, y: y + 31, gray: 0.8, x: x + 12, width: 98)
                draw(pad.occupied ? pad.name : "Empty", size: 16, y: y + 8, gray: 1, x: x + 12, width: 98)
            }
            return canvas
        case let .drumDetail(pad, editTrack, tempo, playing, volume, recordTarget):
            draw(pad.map { "MIDI note \($0.note)" } ?? "MIDI", size: 20, y: 235, gray: 0.8)
            draw(pad.map { $0.occupied ? $0.name : "Empty" } ?? "Fixed bank", size: 38, y: 183, gray: 1)
            draw(String(format: "%.1f BPM · %@", tempo, playing ? "Playing" : "Stopped"),
                 size: 26, y: 124, gray: 0.9)
            draw("Edit: " + editTrack + " · " + volume, size: 22, y: 73, gray: 0.8)
            draw(recordTarget, size: 20, y: 23, gray: 0.9)
            return canvas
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
