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
    case browser(ControlPage, detail: Bool, waveform: Waveform?)
    case drums(DrumLayout)
    case drumDetail(pad: DrumLayout.Pad?, editTrack: String, tempo: Double, playing: Bool, volume: String, recordTarget: String)
    case marker(panel: Int, frame: Int)

    private final class TextStyle {
        let attributes: [NSAttributedString.Key: Any]
        init(size: CGFloat) {
            let font = CTFontCreateUIFontForLanguage(size >= 30 ? .emphasizedSystem : .system, size, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
            attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                          NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
        }
        func line(_ text: String) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        }
    }

    private static let styles = NSCache<NSNumber, TextStyle>()
    private static func style(at size: CGFloat) -> TextStyle {
        let key = NSNumber(value: Double(size))
        if let style = styles.object(forKey: key) { return style }
        let style = TextStyle(size: size)
        styles.setObject(style, forKey: key)
        return style
    }

    public func rendersSame(as previous: PanelFace?) -> Bool {
        if case let .controls(a, panel) = self, case let .controls(b, oldPanel) = previous,
           panel == oldPanel {
            let start = panel * 4
            return a.mode == b.mode && a.title == b.title && a.footer == b.footer &&
                a.columns == b.columns && a.pads == b.pads && a.lights == b.lights &&
                (a.rows ?? []).dropFirst(start).prefix(4).elementsEqual((b.rows ?? []).dropFirst(start).prefix(4))
        }
        return self == previous
    }

    private func renderMeterChanges(after previous: PanelFace?, into canvas: CGContext) -> Bool {
        guard case let .controls(page, panel) = self, page.mode == "Mixer",
              case let .controls(old, oldPanel) = previous, oldPanel == panel, old.mode == "Mixer",
              let rows = page.rows, let prior = old.rows, rows.count == prior.count else { return false }
        var comparable = old
        comparable.applyMeters(rows.map { $0.meter ?? 0 }, generation: page.generation)
        guard rendersSame(as: .controls(comparable, panel: panel)) else { return false }
        for index in rows.indices where index / 4 == panel && rows[index].meter != prior[index].meter {
            let y = CGFloat(174 - (index % 4) * 46)
            canvas.setFillColor(gray: 0.07, alpha: 1)
            canvas.fill(CGRect(x: 15, y: y, width: 176, height: 3))
            Self.drawMeter(rows[index].meter, y: y, into: canvas)
        }
        return true
    }

    private static func drawMeter(_ level: Int?, y: CGFloat, into canvas: CGContext) {
        guard let level, level > 0 else { return }
        canvas.setFillColor(red: 0.3, green: 0.8, blue: 0.5, alpha: 1)
        canvas.fill(CGRect(x: 15, y: y, width: CGFloat(min(level, 8) * 22), height: 3))
    }

    public func render(into canvas: CGContext = MK3DisplayProtocol.makeCanvas(antialias: true),
                       replacing previous: PanelFace? = nil) -> CGContext {
        canvas.saveGState()
        defer { canvas.restoreGState() }
        if renderMeterChanges(after: previous, into: canvas) { return canvas }
        let bounds = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        canvas.setFillColor(gray: 0.07, alpha: 1)
        canvas.fill(bounds)
        func draw(_ text: String, size: CGFloat, y: CGFloat, gray: CGFloat, x: CGFloat = 24, width: CGFloat = 432) {
            let style = Self.style(at: size)
            let original = style.line(text)
            let fitted = CTLineGetTypographicBounds(original, nil, nil, nil) > width
                ? CTLineCreateTruncatedLine(original, width, .end, style.line("…")) ?? original : original
            canvas.setFillColor(gray: gray, alpha: 1)
            canvas.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(fitted, canvas)
        }
        let label: String
        let value: String
        let detail: String
        switch self {
        case .waiting(let status):
            draw("MASCHINE LIVE", size: 15, y: 152, gray: 0.45)
            draw(status, size: 30, y: 108, gray: 0.92)
            return canvas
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
                        let state = page.lights.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? ""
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
                Self.drawMeter(row.meter, y: y - 10, into: canvas)
            }
            draw(page.footer ?? "", size: 14, y: 12, gray: 0.8, x: 12, width: 456)
            return canvas
        case let .browser(page, detail, waveform):
            draw(detail ? (page.title ?? "Selection") : "Places", size: 24, y: 238, gray: 1)
            if detail {
                if let waveform {
                    canvas.setFillColor(red: 0.35, green: 0.8, blue: 0.65, alpha: 1)
                    for (i, peak) in waveform.peaks.enumerated() {
                        let height = max(1, CGFloat(min(1, peak)) * 112)
                        canvas.fill(CGRect(x: 24 + CGFloat(i) * 4.5, y: 151 - height / 2, width: 3, height: height))
                    }
                    draw(String(format: "%.2f s", waveform.seconds), size: 18, y: 72, gray: 0.9)
                } else if page.localFile != nil {
                    draw("Waveform unavailable", size: 18, y: 150, gray: 0.65)
                }
                draw(page.preview ?? "", size: 16, y: 44, gray: 0.82)
                draw(page.footer ?? "", size: 15, y: 16, gray: 0.9)
            } else {
                for (i, row) in (page.rows ?? []).prefix(8).enumerated() {
                    let prefix = row.selected == true ? "› " : "  "
                    draw(prefix + row.label + (row.value == "Folder" ? " /" : ""), size: 19,
                         y: CGFloat(207 - 27 * i), gray: row.selected == true ? 1 : 0.74)
                }
            }
            return canvas
        case let .drums(layout):
            draw(layout.target.isEmpty ? "Layout · " + (layout.layoutTrack ?? "") : layout.target, size: 23, y: 237, gray: 1, x: 8)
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
            canvas.fill(CGRect(x: (frame * (panel + 1) * 20) % 460, y: panel == 0 ? 41 : 173, width: 16, height: 37))
            return canvas
        }
        draw(label, size: 19, y: 216, gray: 0.76)
        draw(value, size: 42, y: 132, gray: 1)
        draw(detail, size: 29, y: 42, gray: 0.9)
        return canvas
    }
}
