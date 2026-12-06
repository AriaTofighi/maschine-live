import CoreGraphics
import CoreText
import Foundation
import MK3Kit
import PadKit

/// Content of one 480 × 272 panel. The desktop preview and USB encoding share a single CoreGraphics canvas.
public enum PanelFace: Equatable {
    case waiting(String)
    case track(name: String, tempo: Double)
    case transport(playing: Bool, volume: String)
    case controls(ControlPage, panel: Int, status: StatusContext? = nil)
    case browser(ControlPage, detail: Bool, waveform: Waveform?, status: StatusContext? = nil)
    case pigmentsBrowser(PigmentsBrowserView, detail: Bool, waveform: Waveform?, status: StatusContext? = nil)
    case drums(DrumLayout, selectedIndex: Int? = nil)
    case drumDetail(pad: DrumLayout.Pad?, editTrack: String, tempo: Double, playing: Bool, volume: String, recordTarget: String)
    case marker(panel: Int, frame: Int)

    private struct RGB {
        let r: CGFloat, g: CGFloat, b: CGFloat
        static let bg = RGB(r: 0.055, g: 0.058, b: 0.068)
        static let card = RGB(r: 0.105, g: 0.112, b: 0.130)
        static let cardHot = RGB(r: 0.165, g: 0.185, b: 0.225)
        static let tab = RGB(r: 0.115, g: 0.122, b: 0.142)
        static let tabActive = RGB(r: 0.185, g: 0.215, b: 0.260)
        static let hairline = RGB(r: 0.20, g: 0.215, b: 0.25)
        static let track = RGB(r: 0.22, g: 0.235, b: 0.27)
        static let teal = RGB(r: 0.24, g: 0.84, b: 0.74)
        static let amber = RGB(r: 1.0, g: 0.66, b: 0.22)
        static let green = RGB(r: 0.26, g: 0.86, b: 0.48)
        static let red = RGB(r: 0.96, g: 0.30, b: 0.32)
        static let blue = RGB(r: 0.32, g: 0.64, b: 1.0)
        static let white = RGB(r: 1.0, g: 1.0, b: 1.0)
        static let textMuted = RGB(r: 0.62, g: 0.65, b: 0.72)

        static func fromHex(_ hex: Int, fallback: RGB = .teal) -> RGB {
            guard hex > 0 else { return fallback }
            let r = CGFloat((hex >> 16) & 255) / 255
            let g = CGFloat((hex >> 8) & 255) / 255
            let b = CGFloat(hex & 255) / 255
            return (r + g + b) < 0.08 ? fallback : RGB(r: r, g: g, b: b)
        }
    }

    private final class TextStyle {
        let attributes: [NSAttributedString.Key: Any]
        let ellipsis: CTLine
        init(size: CGFloat, bold: Bool) {
            let font = CTFontCreateUIFontForLanguage(bold ? .emphasizedSystem : .system, size, nil)
                ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
            attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                          NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
            ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        }
        func line(_ text: String) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        }
    }

    private static let styles = NSCache<NSNumber, TextStyle>()
    private static func style(at size: CGFloat, bold: Bool = false) -> TextStyle {
        let key = NSNumber(value: Int((size * 10).rounded()) * 2 + (bold ? 1 : 0))
        if let style = styles.object(forKey: key) { return style }
        let style = TextStyle(size: size, bold: bold)
        styles.setObject(style, forKey: key)
        return style
    }

    // MARK: - Dirty Equality & Partial Region Helpers

    private static func panelGridEqual<T: Equatable>(_ a: [T]?, _ b: [T]?, panel: Int) -> Bool {
        if a == nil && b == nil { return true }
        guard let a, let b, a.count == b.count else { return false }
        guard a.count == 16 else { return a == b }
        for row in 0..<4 {
            for col in 0..<2 {
                let index = row * 4 + panel * 2 + col
                if a[index] != b[index] { return false }
            }
        }
        return true
    }

    private static func panelSliceEqual<T: Equatable>(_ a: [T]?, _ b: [T]?, start: Int, count: Int) -> Bool {
        (a ?? []).dropFirst(start).prefix(count).elementsEqual((b ?? []).dropFirst(start).prefix(count))
    }

    private static func statusEqualForPanel(_ a: StatusContext?, _ b: StatusContext?, panel: Int) -> Bool {
        if a == nil && b == nil { return true }
        guard let a, let b else { return false }
        let range = (panel * 4)..<(panel * 4 + 4)
        let ta = a.touchedKnobs.filter { range.contains($0) }
        let tb = b.touchedKnobs.filter { range.contains($0) }
        if ta != tb || a.noteRepeatLabel != b.noteRepeatLabel { return false }
        if panel == 0 {
            return a.trackName == b.trackName && a.trackColor == b.trackColor &&
                a.padMode == b.padMode && a.masterMode == b.masterMode
        }
        return a.playing == b.playing && a.recording == b.recording && a.tempo == b.tempo &&
            a.metronome == b.metronome && a.autoArm == b.autoArm &&
            a.deviceLocked == b.deviceLocked && a.stripMode == b.stripMode
    }

    private static func effectiveSelection(_ layout: DrumLayout, override: Int?) -> Int? {
        if let override, layout.pads.indices.contains(override) { return override }
        return layout.pads.firstIndex(where: \.selected)
    }

    private static func drumsContentEqual(_ a: DrumLayout, _ b: DrumLayout) -> Bool {
        guard a.target == b.target, a.layoutTrack == b.layoutTrack, a.pads.count == b.pads.count else { return false }
        for (lhs, rhs) in zip(a.pads.prefix(16), b.pads.prefix(16)) {
            if lhs.note != rhs.note || lhs.name != rhs.name || lhs.occupied != rhs.occupied ||
               lhs.muted != rhs.muted || lhs.solo != rhs.solo || lhs.color != rhs.color {
                return false
            }
        }
        return true
    }

    public func rendersSame(as previous: PanelFace?) -> Bool {
        if case let .controls(a, panel, stA) = self, case let .controls(b, oldPanel, stB) = previous,
           panel == oldPanel {
            guard Self.statusEqualForPanel(stA, stB, panel: panel) else { return false }
            let start = panel * 4
            if a.mode == "Step" && b.mode == "Step" {
                if panel == 0 {
                    return a.title == b.title && a.pads == b.pads && a.lights == b.lights &&
                        a.velocities == b.velocities &&
                        Self.panelSliceEqual(a.softLabels, b.softLabels, start: 0, count: 4)
                } else {
                    return a.rows == b.rows && a.footer == b.footer && a.activeBank == b.activeBank &&
                        Self.panelSliceEqual(a.softLabels, b.softLabels, start: 4, count: 4)
                }
            }
            return a.mode == b.mode && a.title == b.title && a.footer == b.footer &&
                a.activeBank == b.activeBank && a.deviceLocked == b.deviceLocked &&
                a.inRack == b.inRack && a.deviceChain == b.deviceChain && a.activeDevice == b.activeDevice &&
                Self.panelSliceEqual(a.softLabels, b.softLabels, start: start, count: 4) &&
                Self.panelSliceEqual(a.columns, b.columns, start: panel * 2, count: 2) &&
                Self.panelSliceEqual(a.columnColors, b.columnColors, start: panel * 2, count: 2) &&
                Self.panelGridEqual(a.pads, b.pads, panel: panel) &&
                Self.panelGridEqual(a.lights, b.lights, panel: panel) &&
                Self.panelGridEqual(a.padColors, b.padColors, panel: panel) &&
                Self.panelSliceEqual(a.rows, b.rows, start: start, count: 4)
        }
        if case let .drums(a, selA) = self, case let .drums(b, selB) = previous {
            return Self.effectiveSelection(a, override: selA) == Self.effectiveSelection(b, override: selB) &&
                Self.drumsContentEqual(a, b)
        }
        return self == previous
    }

    // MARK: - Low-Level Drawing Primitives

    private static func fillColor(_ rgb: RGB, alpha: CGFloat = 1, into canvas: CGContext) {
        canvas.setFillColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: alpha)
    }

    private static func strokeColor(_ rgb: RGB, alpha: CGFloat = 1, into canvas: CGContext) {
        canvas.setStrokeColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: alpha)
    }

    private static func fillRounded(_ rect: CGRect, radius: CGFloat, color: RGB, alpha: CGFloat = 1, into canvas: CGContext) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        fillColor(color, alpha: alpha, into: canvas)
        canvas.addPath(path)
        canvas.fillPath()
    }

    private static func strokeRounded(_ rect: CGRect, radius: CGFloat, width: CGFloat, color: RGB, alpha: CGFloat = 1, into canvas: CGContext) {
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        strokeColor(color, alpha: alpha, into: canvas)
        canvas.setLineWidth(width)
        canvas.addPath(path)
        canvas.strokePath()
    }

    private static func drawText(_ text: String, size: CGFloat, y: CGFloat, color: RGB = .white,
                                 x: CGFloat = 24, width: CGFloat = 432, bold: Bool = false,
                                 centered: Bool = false, into canvas: CGContext) {
        guard !text.isEmpty else { return }
        let style = Self.style(at: size, bold: bold || size >= 28)
        let original = style.line(text)
        let measured = CTLineGetTypographicBounds(original, nil, nil, nil)
        let fitted = measured > width
            ? CTLineCreateTruncatedLine(original, width, .end, style.ellipsis) ?? original : original
        let drawWidth = min(measured, width)
        let drawX = centered ? x + max(0, (width - drawWidth) / 2) : x
        fillColor(color, into: canvas)
        canvas.textPosition = CGPoint(x: drawX, y: y)
        CTLineDraw(fitted, canvas)
    }

    private static func drawTextGray(_ text: String, size: CGFloat, y: CGFloat, gray: CGFloat,
                                     x: CGFloat = 24, width: CGFloat = 432, into canvas: CGContext) {
        drawText(text, size: size, y: y, color: RGB(r: gray, g: gray, b: gray), x: x, width: width, into: canvas)
    }

    /// Top 28 px tab strip aligned directly beneath physical Screen Buttons D1–D4 (panel 0) and D5–D8 (panel 1).
    private static func drawTopTabs(_ labels: [String], activeIndex: Int?, accent: RGB = .teal, into canvas: CGContext) {
        for col in 0..<4 {
            let label = col < labels.count ? labels[col] : ""
            guard !label.isEmpty else { continue }
            let active = activeIndex == col
            let rect = CGRect(x: CGFloat(col * 120 + 2), y: 246, width: 116, height: 24)
            fillRounded(rect, radius: 5, color: active ? .tabActive : .tab, into: canvas)
            if active {
                fillColor(accent, into: canvas)
                canvas.fill(CGRect(x: rect.minX + 6, y: rect.maxY - 3, width: rect.width - 12, height: 3))
            }
            drawText(label, size: 12.5, y: 253, color: active ? .white : RGB(r: 0.78, g: 0.80, b: 0.86),
                     x: rect.minX + 4, width: rect.width - 8, bold: active, centered: true, into: canvas)
        }
    }

    /// Persistent bottom 24 px status strip across both displays.
    private static func drawStatusBar(_ status: StatusContext?, panel: Int, fallback: String, into canvas: CGContext) {
        fillColor(.hairline, into: canvas)
        canvas.fill(CGRect(x: 0, y: 24, width: 480, height: 1))
        guard let s = status else {
            drawText(fallback, size: 12.5, y: 6, color: .textMuted, x: 10, width: 460, into: canvas)
            return
        }
        if panel == 0 {
            let tc = RGB.fromHex(s.trackColor, fallback: .teal)
            fillRounded(CGRect(x: 8, y: 7, width: 10, height: 10), radius: 5, color: tc, into: canvas)
            drawText(s.trackName.isEmpty ? "Live" : s.trackName, size: 13, y: 6, color: .white, x: 24, width: 210, bold: true, into: canvas)
            // Pad mode pill
            let badge = s.padMode.uppercased()
            fillRounded(CGRect(x: 242, y: 4, width: 76, height: 16), radius: 4, color: .tabActive, into: canvas)
            drawText(badge, size: 10.5, y: 8, color: .teal, x: 244, width: 72, bold: true, centered: true, into: canvas)
            if !s.masterMode.isEmpty {
                fillRounded(CGRect(x: 326, y: 4, width: 98, height: 16), radius: 4, color: .amber, alpha: 0.24, into: canvas)
                drawText("4D · " + s.masterMode.uppercased(), size: 10.5, y: 8, color: .amber, x: 328, width: 94, bold: true, centered: true, into: canvas)
            } else if !s.noteRepeatLabel.isEmpty {
                fillRounded(CGRect(x: 326, y: 4, width: 98, height: 16), radius: 4, color: .amber, alpha: 0.28, into: canvas)
                drawText("REPEAT " + s.noteRepeatLabel, size: 10.5, y: 8, color: .amber, x: 328, width: 94, bold: true, centered: true, into: canvas)
            }
        } else {
            let stateColor: RGB = s.recording ? .red : (s.playing ? .green : .textMuted)
            let symbol = s.recording ? "● REC" : (s.playing ? "▶ PLAY" : "■ STOP")
            drawText(symbol, size: 12.5, y: 6, color: stateColor, x: 10, width: 68, bold: true, into: canvas)
            drawText(String(format: "%.1f BPM", s.tempo), size: 12.5, y: 6, color: .white, x: 84, width: 88, bold: true, into: canvas)
            var px: CGFloat = 188
            func pill(_ text: String, _ active: Bool, _ col: RGB) {
                let w: CGFloat = CGFloat(max(40, text.count * 8 + 14))
                fillRounded(CGRect(x: px, y: 4, width: w, height: 16), radius: 4, color: active ? col : .tab, alpha: active ? 0.28 : 1, into: canvas)
                drawText(text, size: 10.5, y: 8, color: active ? col : .textMuted, x: px + 2, width: w - 4, bold: active, centered: true, into: canvas)
                px += w + 6
            }
            pill("MET", s.metronome, .teal)
            pill("AUTO", s.autoArm, .red)
            if s.deviceLocked { pill("LOCK", true, .amber) }
            pill(s.stripMode.uppercased(), true, .blue)
        }
    }

    /// Rotary arc dial for a Device/Channel/Step knob column (120 px wide).
    private static func drawKnobColumn(col: Int, row: ControlPage.Row, accent: RGB, touched: Bool,
                                       topY: CGFloat = 216, bottomY: CGFloat = 28, into canvas: CGContext) {
        let card = CGRect(x: CGFloat(col * 120 + 3), y: bottomY, width: 114, height: topY - bottomY)
        fillRounded(card, radius: 7, color: touched ? .cardHot : .card, into: canvas)
        if touched {
            strokeRounded(card.insetBy(dx: 1, dy: 1), radius: 6, width: 1.8, color: accent, into: canvas)
        }
        guard !row.label.isEmpty else { return }
        let disabled = row.disabled == true
        let labelColor: RGB = disabled ? .textMuted : (touched ? .white : RGB(r: 0.85, g: 0.88, b: 0.94))
        drawText(row.label, size: 13.5, y: topY - 22, color: labelColor, x: card.minX + 5, width: card.width - 10,
                 bold: touched, centered: true, into: canvas)

        let norm = max(0, min(1, CGFloat(row.norm ?? 0)))
        let cx = card.midX
        let cy = bottomY + (topY - bottomY) * 0.50 + 4
        let radius: CGFloat = 31
        // CoreGraphics angles: 0 = 3 o'clock, counter-clockwise.
        // 225° (7:30) clockwise by 270° to -45° (4:30).
        let startAngle: CGFloat = 5 * .pi / 4
        let endAngle: CGFloat = -.pi / 4
        let sweep: CGFloat = 3 * .pi / 2

        // Background track arc
        canvas.saveGState()
        canvas.setLineCap(.round)
        strokeColor(.track, into: canvas)
        canvas.setLineWidth(5.5)
        canvas.addArc(center: CGPoint(x: cx, y: cy), radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: true)
        canvas.strokePath()

        let valueAngle = startAngle - norm * sweep
        let dialColor: RGB = disabled ? .textMuted : (row.quantized == true ? .amber : accent)

        if row.bipolar == true {
            let centerAngle: CGFloat = .pi / 2 // 12 o'clock
            // Center tick
            strokeColor(.textMuted, into: canvas)
            canvas.setLineWidth(1.5)
            canvas.move(to: CGPoint(x: cx, y: cy + radius + 3))
            canvas.addLine(to: CGPoint(x: cx, y: cy + radius + 7))
            canvas.strokePath()
            if abs(norm - 0.5) > 0.005 {
                strokeColor(dialColor, into: canvas)
                canvas.setLineWidth(6.0)
                canvas.addArc(center: CGPoint(x: cx, y: cy), radius: radius,
                              startAngle: centerAngle, endAngle: valueAngle, clockwise: norm > 0.5)
                canvas.strokePath()
            }
        } else if norm > 0.005 {
            strokeColor(dialColor, into: canvas)
            canvas.setLineWidth(6.0)
            canvas.addArc(center: CGPoint(x: cx, y: cy), radius: radius,
                          startAngle: startAngle, endAngle: valueAngle, clockwise: true)
            canvas.strokePath()
        }

        // Indicator dot + inner pointer
        let px = cx + cos(valueAngle) * (radius - 9)
        let py = cy + sin(valueAngle) * (radius - 9)
        strokeColor(touched ? .white : dialColor, into: canvas)
        canvas.setLineWidth(2.4)
        canvas.move(to: CGPoint(x: cx, y: cy))
        canvas.addLine(to: CGPoint(x: px, y: py))
        canvas.strokePath()
        fillRounded(CGRect(x: cx - 3.5, y: cy - 3.5, width: 7, height: 7), radius: 3.5, color: touched ? .white : .textMuted, into: canvas)
        canvas.restoreGState()

        // Formatted value readout below dial
        let valSize: CGFloat = touched ? 16.5 : 15
        drawText(row.value, size: valSize, y: bottomY + 14, color: disabled ? .textMuted : .white,
                 x: card.minX + 4, width: card.width - 8, bold: true, centered: true, into: canvas)
    }

    // MARK: - Mixer Vertical Channel Strip + Fast Dirty-Rect Meter Updates

    private static func mixerMeterRect(col: Int) -> CGRect {
        CGRect(x: CGFloat(col * 120 + 20), y: 76, width: 18, height: 120)
    }

    private static func drawVerticalMeter(_ level: Int?, col: Int, into canvas: CGContext) {
        let box = mixerMeterRect(col: col)
        fillColor(RGB(r: 0.06, g: 0.065, b: 0.08), into: canvas)
        canvas.fill(box)
        let lit = max(0, min(8, level ?? 0))
        let segH: CGFloat = 12
        let gap: CGFloat = 2
        for s in 0..<8 {
            let y = box.minY + 4 + CGFloat(s) * (segH + gap)
            let color: RGB
            if s < lit {
                color = s >= 7 ? .red : (s >= 5 ? .amber : .green)
            } else {
                color = RGB(r: 0.14, g: 0.15, b: 0.18)
            }
            fillColor(color, into: canvas)
            canvas.fill(CGRect(x: box.minX + 2, y: y, width: box.width - 4, height: segH))
        }
    }

    private func renderMeterChanges(after previous: PanelFace?, into canvas: CGContext) -> [MK3DisplayProtocol.DirtyRect]? {
        guard case let .controls(page, panel, stA) = self, page.mode == "Mixer",
              case let .controls(old, oldPanel, stB) = previous, oldPanel == panel, old.mode == "Mixer",
              Self.statusEqualForPanel(stA, stB, panel: panel),
              let rows = page.rows, let prior = old.rows, rows.count == prior.count else { return nil }
        var comparable = old
        comparable.applyMeters(rows.map { $0.meter ?? 0 }, generation: page.generation)
        guard rendersSame(as: .controls(comparable, panel: panel, status: stB)) else { return nil }
        var dirty = [MK3DisplayProtocol.DirtyRect]()
        for index in rows.indices where index / 4 == panel && rows[index].meter != prior[index].meter {
            let col = index % 4
            let box = Self.mixerMeterRect(col: col)
            Self.drawVerticalMeter(rows[index].meter, col: col, into: canvas)
            dirty.append(MK3DisplayProtocol.DirtyRect(
                x: Int(box.minX)..<Int(box.maxX),
                y: (canvas.height - Int(box.maxY))..<(canvas.height - Int(box.minY))
            ))
        }
        return dirty
    }

    private func renderDrumDetailChanges(after previous: PanelFace?, into canvas: CGContext) -> Range<Int>? {
        guard case let .drumDetail(pad, editTrack, tempo, playing, volume, recordTarget) = self,
              case let .drumDetail(_, oldEditTrack, oldTempo, oldPlaying, oldVolume, oldRecordTarget) = previous,
              editTrack == oldEditTrack, tempo == oldTempo, playing == oldPlaying,
              volume == oldVolume, recordTarget == oldRecordTarget else { return nil }
        let bandMinY = 166
        let bandHeight = canvas.height - bandMinY
        Self.fillColor(.bg, into: canvas)
        canvas.fill(CGRect(x: 0, y: CGFloat(bandMinY), width: CGFloat(canvas.width), height: CGFloat(bandHeight)))
        Self.drawDrumDetailHeader(pad: pad, into: canvas)
        return 0..<bandHeight
    }

    private static func drawDrumDetailHeader(pad: DrumLayout.Pad?, into canvas: CGContext) {
        let card = CGRect(x: 12, y: 172, width: 456, height: 88)
        fillRounded(card, radius: 8, color: .card, into: canvas)
        if let pad, pad.occupied {
            let accent = RGB.fromHex(pad.color, fallback: .teal)
            fillRounded(CGRect(x: card.minX + 6, y: card.minY + 8, width: 6, height: card.height - 16), radius: 3, color: accent, into: canvas)
        }
        drawText(pad.map { "PAD · MIDI NOTE \($0.note)" } ?? "MIDI DRUMS", size: 14, y: 235, color: .textMuted, x: 28, width: 420, bold: true, into: canvas)
        drawText(pad.map { $0.occupied ? $0.name : "Empty Pad" } ?? "Fixed Bank", size: 34, y: 186, color: .white, x: 28, width: 420, bold: true, into: canvas)
    }

    private static func drumPadBox(_ index: Int) -> CGRect {
        CGRect(x: CGFloat((index % 4) * 120 + 3), y: CGFloat((index / 4) * 57 + 3), width: 114, height: 52)
    }

    private func renderDrumSelectionChanges(after previous: PanelFace?, into canvas: CGContext) -> [MK3DisplayProtocol.DirtyRect]? {
        guard case let .drums(layout, sel) = self,
              case let .drums(oldLayout, oldSel) = previous,
              Self.drumsContentEqual(layout, oldLayout) else { return nil }
        let oldIndex = Self.effectiveSelection(oldLayout, override: oldSel)
        let newIndex = Self.effectiveSelection(layout, override: sel)
        guard oldIndex != newIndex else { return [] }
        var dirty = [MK3DisplayProtocol.DirtyRect]()
        func rect(for box: CGRect) -> MK3DisplayProtocol.DirtyRect {
            MK3DisplayProtocol.DirtyRect(
                x: Int(box.minX)..<Int(box.maxX),
                y: (canvas.height - Int(box.maxY))..<(canvas.height - Int(box.minY))
            )
        }
        if let oldIndex, oldIndex < 16 {
            let box = Self.drumPadBox(oldIndex)
            let pad = layout.pads[oldIndex]
            canvas.setFillColor(gray: pad.occupied ? 0.17 : 0.09, alpha: 1)
            canvas.fill(CGRect(x: box.minX, y: box.minY, width: box.width, height: 2))
            canvas.fill(CGRect(x: box.minX, y: box.maxY - 2, width: box.width, height: 2))
            canvas.fill(CGRect(x: box.minX, y: box.minY, width: 2, height: box.height))
            canvas.fill(CGRect(x: box.maxX - 2, y: box.minY, width: 2, height: box.height))
            dirty.append(rect(for: box))
        }
        if let newIndex, newIndex < 16 {
            let box = Self.drumPadBox(newIndex)
            canvas.setStrokeColor(gray: 1, alpha: 1)
            canvas.stroke(box.insetBy(dx: 1, dy: 1), width: 2)
            dirty.append(rect(for: box))
        }
        return dirty
    }

    // MARK: - Public Rendering API

    public func render(into canvas: CGContext = MK3DisplayProtocol.makeCanvas(antialias: true),
                       replacing previous: PanelFace? = nil) -> CGContext {
        _ = renderDirtyRegions(into: canvas, replacing: previous)
        return canvas
    }

    @discardableResult
    public func renderDirtyRows(into canvas: CGContext, replacing previous: PanelFace? = nil) -> Range<Int> {
        let regions = renderDirtyRegions(into: canvas, replacing: previous)
        guard let first = regions.first else { return 0..<0 }
        let top = regions.reduce(first.y.lowerBound) { min($0, $1.y.lowerBound) }
        let bottom = regions.reduce(first.y.upperBound) { max($0, $1.y.upperBound) }
        return top..<bottom
    }

    @discardableResult
    public func renderDirtyRegions(into canvas: CGContext, replacing previous: PanelFace? = nil) -> [MK3DisplayProtocol.DirtyRect] {
        canvas.saveGState()
        defer { canvas.restoreGState() }
        if let dirty = renderMeterChanges(after: previous, into: canvas) { return dirty }
        if let dirty = renderDrumDetailChanges(after: previous, into: canvas) {
            return dirty.isEmpty ? [] : [MK3DisplayProtocol.DirtyRect(x: 0..<canvas.width, y: dirty)]
        }
        if let dirty = renderDrumSelectionChanges(after: previous, into: canvas) { return dirty }

        let fullRegions = [MK3DisplayProtocol.DirtyRect(x: 0..<canvas.width, y: 0..<canvas.height)]
        let bounds = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        Self.fillColor(.bg, into: canvas)
        canvas.fill(bounds)

        switch self {
        case .waiting(let status):
            Self.fillRounded(CGRect(x: 24, y: 92, width: 432, height: 92), radius: 10, color: .card, into: canvas)
            Self.fillRounded(CGRect(x: 32, y: 104, width: 5, height: 68), radius: 2.5, color: .teal, into: canvas)
            Self.drawText("MASCHINE LIVE", size: 13.5, y: 152, color: .teal, x: 48, width: 390, bold: true, into: canvas)
            Self.drawText(status, size: 28, y: 112, color: .white, x: 48, width: 390, bold: true, into: canvas)
            return fullRegions

        case let .track(name, tempo):
            Self.drawTopTabs(["Drums", "Keys", "Chords", "Session"], activeIndex: 0, into: canvas)
            Self.fillRounded(CGRect(x: 12, y: 36, width: 456, height: 196), radius: 10, color: .card, into: canvas)
            Self.fillRounded(CGRect(x: 22, y: 52, width: 6, height: 164), radius: 3, color: .teal, into: canvas)
            Self.drawText("SELECTED TRACK", size: 14, y: 198, color: .textMuted, x: 40, width: 410, bold: true, into: canvas)
            Self.drawText(name, size: 40, y: 132, color: .white, x: 40, width: 410, bold: true, into: canvas)
            Self.drawText(String(format: "%.1f BPM  ·  Press PLUG-IN or MIXER for knobs", tempo),
                          size: 16, y: 66, color: .teal, x: 40, width: 410, into: canvas)
            return fullRegions

        case let .transport(playing, volume):
            Self.drawTopTabs(["Plug-in", "Mixer", "Channel", "Browser"], activeIndex: nil, into: canvas)
            Self.fillRounded(CGRect(x: 12, y: 36, width: 456, height: 196), radius: 10, color: .card, into: canvas)
            let stateColor: RGB = playing ? .green : .textMuted
            Self.fillRounded(CGRect(x: 22, y: 52, width: 6, height: 164), radius: 3, color: stateColor, into: canvas)
            Self.drawText("TRANSPORT", size: 14, y: 198, color: .textMuted, x: 40, width: 410, bold: true, into: canvas)
            Self.drawText(playing ? "▶ Playing" : "■ Stopped", size: 38, y: 132, color: playing ? .green : .white, x: 40, width: 410, bold: true, into: canvas)
            Self.drawText("Track Volume   " + volume, size: 22, y: 66, color: RGB(r: 0.86, g: 0.89, b: 0.94), x: 40, width: 410, into: canvas)
            return fullRegions

        case let .controls(page, panel, status):
            renderControls(page: page, panel: panel, status: status, into: canvas)
            return fullRegions

        case let .browser(page, detail, waveform, status):
            renderPlacesBrowser(page: page, detail: detail, waveform: waveform, status: status, into: canvas)
            return fullRegions

        case let .pigmentsBrowser(view, detail, waveform, status):
            renderPigmentsBrowser(view: view, detail: detail, waveform: waveform, status: status, into: canvas)
            return fullRegions

        case let .drums(layout, selectedOverride):
            let selected = Self.effectiveSelection(layout, override: selectedOverride)
            Self.drawText(layout.target.isEmpty ? "Layout · " + (layout.layoutTrack ?? "") : layout.target,
                          size: 20, y: 242, color: .white, x: 8, width: 464, bold: true, into: canvas)
            for (index, pad) in layout.pads.prefix(16).enumerated() {
                let box = Self.drumPadBox(index)
                let x = box.minX, y = box.minY
                canvas.setFillColor(gray: pad.occupied ? 0.17 : 0.09, alpha: 1)
                canvas.fill(box)
                if index == selected {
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
                Self.drawTextGray("\(index + 1) · \(pad.note)" + flags, size: 13.5, y: y + 31, gray: 0.78, x: x + 12, width: 98, into: canvas)
                Self.drawTextGray(pad.occupied ? pad.name : "Empty", size: 15.5, y: y + 8, gray: 1, x: x + 12, width: 98, into: canvas)
            }
            return fullRegions

        case let .drumDetail(pad, editTrack, tempo, playing, volume, recordTarget):
            Self.drawDrumDetailHeader(pad: pad, into: canvas)
            Self.fillRounded(CGRect(x: 12, y: 62, width: 456, height: 96), radius: 8, color: .card, into: canvas)
            Self.drawText(String(format: "%.1f BPM  ·  %@", tempo, playing ? "▶ Playing" : "■ Stopped"),
                          size: 22, y: 120, color: playing ? .green : .white, x: 28, width: 424, bold: true, into: canvas)
            Self.drawText("Track: " + editTrack + "   ·   " + volume, size: 18, y: 78, color: RGB(r: 0.80, g: 0.84, b: 0.90), x: 28, width: 424, into: canvas)
            if !recordTarget.isEmpty {
                Self.fillRounded(CGRect(x: 12, y: 14, width: 456, height: 36), radius: 6, color: .red, alpha: 0.22, into: canvas)
                Self.drawText(recordTarget, size: 15.5, y: 24, color: .white, x: 24, width: 432, bold: true, into: canvas)
            }
            return fullRegions

        case let .marker(panel, frame):
            canvas.setFillColor(red: panel == 0 ? 0.4 : 0, green: 0.1, blue: panel == 1 ? 0.5 : 0, alpha: 1)
            canvas.fill(bounds)
            canvas.setFillColor(gray: 1, alpha: 1)
            canvas.fill(CGRect(x: (frame * (panel + 1) * 20) % 460, y: panel == 0 ? 41 : 173, width: 16, height: 37))
            return fullRegions
        }
    }

    // MARK: - Controls Modes (Device, Channel, Mixer, Session, Step, Keys, Chords)

    private func renderControls(page: ControlPage, panel: Int, status: StatusContext?, into canvas: CGContext) {
        let repeatRates = ["1/4", "1/8", "1/8T", "1/16", "1/16T", "1/32", "", ""]
        let repeatActive = status.flatMap { s -> Int? in s.noteRepeatLabel.isEmpty ? nil : repeatRates.firstIndex(of: s.noteRepeatLabel) }

        func drawTabs(_ labels: [String], active: Int?, accent: RGB = .teal) {
            if let rIdx = repeatActive {
                let slice = Array(repeatRates.dropFirst(panel * 4).prefix(4))
                let localActive = (rIdx / 4 == panel) ? (rIdx % 4) : nil
                Self.drawTopTabs(slice, activeIndex: localActive, accent: .amber, into: canvas)
            } else {
                Self.drawTopTabs(labels, activeIndex: active, accent: accent, into: canvas)
            }
        }

        switch page.mode {
        case "Device", "Channel":
            let tabs = Array((page.softLabels ?? []).dropFirst(panel * 4).prefix(4))
            let activeTab: Int? = {
                guard page.mode == "Device", let ab = page.activeBank else { return nil }
                let local = ab % 8
                return local / 4 == panel ? local % 4 : nil
            }()
            let accent = RGB.fromHex(status?.trackColor ?? 0, fallback: .teal)
            drawTabs(tabs, active: activeTab, accent: accent)

            // Device chain / title bar (y: 218...242)
            if panel == 0 {
                let header = (page.inRack == true ? "↳ " : "") + (page.title ?? page.mode)
                Self.drawText(header, size: 15, y: 223, color: .white, x: 10, width: 340, bold: true, into: canvas)
                if page.deviceLocked == true {
                    Self.fillRounded(CGRect(x: 396, y: 220, width: 76, height: 18), radius: 4, color: .amber, alpha: 0.25, into: canvas)
                    Self.drawText("LOCKED", size: 11, y: 224, color: .amber, x: 398, width: 72, bold: true, centered: true, into: canvas)
                }
            } else {
                let chain = (page.deviceChain ?? []).enumerated().map { idx, n in
                    idx == page.activeDevice ? "[\(n)]" : n
                }.joined(separator: " › ")
                let bankInfo = (page.banks?.count ?? 0) > 1 ? "Bank \((page.activeBank ?? 0) + 1)/\(page.banks!.count)" : ""
                Self.drawText(chain.isEmpty ? (page.title ?? "") : chain, size: 13, y: 224, color: .textMuted, x: 10, width: 365, into: canvas)
                if !bankInfo.isEmpty {
                    Self.drawText(bankInfo, size: 12.5, y: 224, color: .teal, x: 382, width: 90, bold: true, centered: true, into: canvas)
                }
            }

            let rows = page.rows ?? []
            for col in 0..<4 {
                let idx = panel * 4 + col
                if idx < rows.count {
                    let isTouched = status?.touchedKnobs.contains(idx) == true
                    Self.drawKnobColumn(col: col, row: rows[idx], accent: accent, touched: isTouched, into: canvas)
                } else {
                    Self.fillRounded(CGRect(x: CGFloat(col * 120 + 3), y: 28, width: 114, height: 188), radius: 7, color: .card, alpha: 0.45, into: canvas)
                }
            }
            Self.drawStatusBar(status, panel: panel, fallback: page.footer ?? "", into: canvas)

        case "Mixer":
            let rows = page.rows ?? []
            let tabs = (0..<4).map { col -> String in
                let idx = panel * 4 + col
                return idx < rows.count ? rows[idx].label : ""
            }
            let selectedCol = (0..<4).first { col in
                let idx = panel * 4 + col
                return idx < rows.count && rows[idx].selected == true
            }
            drawTabs(tabs, active: selectedCol, accent: .teal)

            for col in 0..<4 {
                let idx = panel * 4 + col
                let card = CGRect(x: CGFloat(col * 120 + 3), y: 28, width: 114, height: 212)
                guard idx < rows.count else {
                    Self.fillRounded(card, radius: 7, color: .card, alpha: 0.35, into: canvas)
                    continue
                }
                let row = rows[idx]
                let tc = RGB.fromHex(row.color ?? 0, fallback: .teal)
                let touched = status?.touchedKnobs.contains(idx) == true
                Self.fillRounded(card, radius: 7, color: touched ? .cardHot : .card, into: canvas)
                if row.selected == true || touched {
                    Self.strokeRounded(card.insetBy(dx: 1, dy: 1), radius: 6, width: 1.6, color: touched ? .amber : tc, into: canvas)
                }
                // Color accent top bar + track name
                Self.fillRounded(CGRect(x: card.minX + 4, y: card.maxY - 8, width: card.width - 8, height: 4), radius: 2, color: tc, into: canvas)
                Self.drawText(row.label, size: 13, y: card.maxY - 26, color: .white, x: card.minX + 5, width: card.width - 10, bold: row.selected == true, centered: true, into: canvas)

                // Left side: vertical live peak meter (exact rect matched by renderMeterChanges!)
                Self.drawVerticalMeter(row.meter, col: col, into: canvas)

                // Right side: vertical fader track (or bipolar pan bar)
                let norm = max(0, min(1, CGFloat(row.norm ?? 0)))
                let faderBox = CGRect(x: CGFloat(col * 120 + 58), y: 76, width: 42, height: 120)
                if row.bipolar == true {
                    let cy = faderBox.midY
                    Self.fillRounded(CGRect(x: faderBox.minX, y: cy - 4, width: faderBox.width, height: 8), radius: 4, color: .track, into: canvas)
                    let midX = faderBox.midX
                    let targetX = faderBox.minX + norm * faderBox.width
                    let fillRect = CGRect(x: min(midX, targetX), y: cy - 4, width: max(2, abs(targetX - midX)), height: 8)
                    Self.fillRounded(fillRect, radius: 3, color: tc, into: canvas)
                    Self.fillColor(.white, into: canvas)
                    canvas.fill(CGRect(x: midX - 0.75, y: cy - 10, width: 1.5, height: 20))
                } else {
                    let railX = faderBox.midX - 3
                    Self.fillRounded(CGRect(x: railX, y: faderBox.minY, width: 6, height: faderBox.height), radius: 3, color: .track, into: canvas)
                    let fillH = norm * faderBox.height
                    Self.fillRounded(CGRect(x: railX, y: faderBox.minY, width: 6, height: max(2, fillH)), radius: 3, color: tc, into: canvas)
                    let thumbY = faderBox.minY + fillH - 5
                    Self.fillRounded(CGRect(x: faderBox.midX - 13, y: max(faderBox.minY, min(faderBox.maxY - 10, thumbY)), width: 26, height: 10), radius: 3, color: .white, into: canvas)
                }

                // Value readout
                Self.drawText(row.value, size: 13.5, y: 54, color: .white, x: card.minX + 4, width: card.width - 8, bold: true, centered: true, into: canvas)

                // Bottom M / S / R pills
                let badges: [(String, Bool, RGB)] = [
                    ("M", row.mute == true, .amber),
                    ("S", row.solo == true, .blue),
                    ("R", row.arm == true, .red),
                ]
                for (bi, (lbl, on, colr)) in badges.enumerated() {
                    let bx = card.minX + 6 + CGFloat(bi) * 35
                    let bRect = CGRect(x: bx, y: 32, width: 32, height: 16)
                    Self.fillRounded(bRect, radius: 3, color: on ? colr : RGB(r: 0.16, g: 0.17, b: 0.20), into: canvas)
                    Self.drawText(lbl, size: 10.5, y: 36, color: on ? .bg : .textMuted, x: bx, width: 32, bold: true, centered: true, into: canvas)
                }
            }
            Self.drawStatusBar(status, panel: panel, fallback: (page.title ?? "Mixer") + " · " + (page.footer ?? ""), into: canvas)

        case "Step":
            let tabs = Array((page.softLabels ?? []).dropFirst(panel * 4).prefix(4))
            let activeTab: Int? = {
                guard let ab = page.activeBank else { return nil }
                return ab / 4 == panel ? ab % 4 : nil
            }()
            drawTabs(tabs, active: activeTab, accent: .teal)
            if panel == 0 {
                Self.drawText(page.title ?? "Step", size: 15, y: 223, color: .white, x: 10, width: 460, bold: true, into: canvas)
                if let pads = page.pads, pads.count == 16 {
                    let lights = page.lights ?? []
                    let vels = page.velocities ?? []
                    for row in 0..<4 {
                        for col in 0..<4 {
                            let idx = row * 4 + col
                            let x = CGFloat(col * 120 + 4)
                            let y = CGFloat(172 - row * 47)
                            let box = CGRect(x: x, y: y, width: 112, height: 42)
                            let state = idx < lights.count ? lights[idx] : "empty"
                            let bg: RGB = state == "off" ? RGB(r: 0.07, g: 0.075, b: 0.09) : (state == "clip" || state == "root" ? .cardHot : .card)
                            Self.fillRounded(box, radius: 5, color: bg, into: canvas)
                            let vel = idx < vels.count ? vels[idx] : 0
                            if vel > 0 {
                                let barW = max(6, (box.width - 8) * CGFloat(vel) / 127.0)
                                Self.fillRounded(CGRect(x: box.minX + 4, y: box.minY + 4, width: barW, height: 7),
                                                 radius: 2.5, color: state == "root" ? .amber : .teal, into: canvas)
                            }
                            if state == "root" {
                                Self.strokeRounded(box.insetBy(dx: 1, dy: 1), radius: 4, width: 1.8, color: .amber, into: canvas)
                            }
                            Self.drawText(pads[idx], size: 15, y: y + 18, color: state == "off" ? .textMuted : .white,
                                          x: box.minX + 6, width: box.width - 12, bold: vel > 0, centered: true, into: canvas)
                        }
                    }
                } else {
                    Self.drawText(page.footer ?? "Select a looping MIDI clip", size: 18, y: 120, color: .textMuted, x: 24, width: 432, centered: true, into: canvas)
                }
            } else {
                Self.drawText("STEP PARAMETERS", size: 14, y: 223, color: .textMuted, x: 10, width: 460, bold: true, into: canvas)
                let rows = page.rows ?? []
                for col in 0..<4 {
                    if col < rows.count {
                        let isTouched = status?.touchedKnobs.contains(col) == true
                        Self.drawKnobColumn(col: col, row: rows[col], accent: .amber, touched: isTouched, into: canvas)
                    } else {
                        Self.fillRounded(CGRect(x: CGFloat(col * 120 + 3), y: 28, width: 114, height: 188), radius: 7, color: .card, alpha: 0.4, into: canvas)
                    }
                }
            }
            Self.drawStatusBar(status, panel: panel, fallback: page.footer ?? "", into: canvas)

        default:
            // Session, Keys, Chords (4x4 visual pad matrix split cleanly 2 cols left, 2 cols right)
            let tabs = Array((page.softLabels ?? []).dropFirst(panel * 4).prefix(4))
            drawTabs(tabs, active: nil, accent: page.mode == "Chords" ? .amber : .teal)

            if page.mode == "Session" {
                for col in 0..<2 {
                    let cIdx = panel * 2 + col
                    let x = CGFloat(col * 240 + 4)
                    if let columns = page.columns, cIdx < columns.count {
                        let cColor = RGB.fromHex((page.columnColors?.indices.contains(cIdx) == true) ? page.columnColors![cIdx] : 0, fallback: .teal)
                        Self.fillRounded(CGRect(x: x, y: 220, width: 232, height: 21), radius: 4, color: cColor, alpha: 0.25, into: canvas)
                        Self.drawText(columns[cIdx], size: 13.5, y: 225, color: .white, x: x + 8, width: 216, bold: true, into: canvas)
                    }
                }
            } else {
                Self.drawText(page.title ?? page.mode, size: 16, y: 223, color: .white, x: 10, width: 460, bold: true, into: canvas)
            }

            if let pads = page.pads, pads.count == 16 {
                let lights = page.lights ?? []
                let padColors = page.padColors ?? []
                for row in 0..<4 {
                    for col in 0..<2 {
                        let column = panel * 2 + col
                        let index = row * 4 + column
                        let x = CGFloat(col * 240 + 4)
                        let y = CGFloat(171 - row * 47)
                        let box = CGRect(x: x, y: y, width: 232, height: 42)
                        let state = index < lights.count ? lights[index] : ""
                        let rawHex = index < padColors.count ? padColors[index] : 0
                        let accent: RGB = {
                            switch state {
                            case "playing": return .green
                            case "record": return .red
                            case "queued": return .amber
                            case "root": return .teal
                            case "key": return .blue
                            case "clip": return RGB.fromHex(rawHex, fallback: .blue)
                            default: return .track
                            }
                        }()
                        let isDim = state == "empty" || state == "off"
                        let fill: RGB = (state == "playing" || state == "record" || state == "root") ? .cardHot : .card
                        Self.fillRounded(box, radius: 6, color: fill, alpha: isDim ? 0.55 : 1, into: canvas)
                        if !isDim {
                            Self.fillRounded(CGRect(x: box.minX + 4, y: box.minY + 5, width: 5, height: box.height - 10), radius: 2.5, color: accent, into: canvas)
                        }
                        if state == "playing" || state == "record" || state == "queued" {
                            Self.strokeRounded(box.insetBy(dx: 1, dy: 1), radius: 5, width: 1.5, color: accent, into: canvas)
                        }
                        let prefix = ["playing": "▶ ", "queued": "… ", "record": "● ", "root": "◆ "][state] ?? ""
                        Self.drawText(prefix + pads[index], size: 17, y: y + 13, color: isDim ? .textMuted : .white,
                                      x: box.minX + 16, width: box.width - 22, bold: !isDim, into: canvas)
                    }
                }
            }
            Self.drawStatusBar(status, panel: panel, fallback: page.footer ?? "", into: canvas)
        }
    }

    // MARK: - Live Places Browser

    private func renderPlacesBrowser(page: ControlPage, detail: Bool, waveform: Waveform?, status: StatusContext?, into canvas: CGContext) {
        let tabs = Array((page.softLabels ?? ["Places", "Pigments", "◀ Back", "Open", "", "", "Stop Prev", "Load"]).dropFirst(detail ? 4 : 0).prefix(4))
        Self.drawTopTabs(tabs, activeIndex: detail ? nil : 0, accent: .teal, into: canvas)
        if detail {
            Self.drawText(page.title ?? "Selection", size: 20, y: 215, color: .white, x: 14, width: 452, bold: true, into: canvas)
            Self.fillRounded(CGRect(x: 12, y: 74, width: 456, height: 130), radius: 8, color: .card, into: canvas)
            if let waveform {
                Self.fillColor(.teal, into: canvas)
                for (i, peak) in waveform.peaks.enumerated() {
                    let h = max(2, CGFloat(min(1, peak)) * 98)
                    canvas.fill(CGRect(x: 24 + CGFloat(i) * 4.5, y: 142 - h / 2, width: 3, height: h))
                }
                Self.drawText(String(format: "%.2f s", waveform.seconds), size: 14, y: 82, color: .textMuted, x: 24, width: 120, into: canvas)
            } else if page.localFile != nil {
                Self.drawText("Decoding waveform…", size: 16, y: 132, color: .textMuted, x: 24, width: 432, centered: true, into: canvas)
            } else {
                Self.drawText(page.preview ?? "", size: 16, y: 132, color: .textMuted, x: 24, width: 432, centered: true, into: canvas)
            }
            Self.drawText(page.footer ?? "", size: 14, y: 40, color: .teal, x: 14, width: 452, bold: true, into: canvas)
        } else {
            for (i, row) in (page.rows ?? []).prefix(8).enumerated() {
                let y = CGFloat(214 - 26 * i)
                let selected = row.selected == true
                if selected {
                    Self.fillRounded(CGRect(x: 6, y: y - 5, width: 468, height: 24), radius: 5, color: .tabActive, into: canvas)
                    Self.fillRounded(CGRect(x: 8, y: y - 3, width: 4, height: 20), radius: 2, color: .teal, into: canvas)
                }
                let text = row.label + (row.value == "Folder" ? "  ▸" : "")
                Self.drawText(text, size: 16.5, y: y, color: selected ? .white : RGB(r: 0.74, g: 0.78, b: 0.84),
                              x: 18, width: 446, bold: selected, into: canvas)
            }
        }
        Self.drawStatusBar(status, panel: detail ? 1 : 0, fallback: page.preview ?? "", into: canvas)
    }

    // MARK: - Pigments NKS Browser

    private func renderPigmentsBrowser(view: PigmentsBrowserView, detail: Bool, waveform: Waveform?, status: StatusContext?, into canvas: CGContext) {
        if !detail {
            let tabs = ["Places", view.typeFilter, view.charFilter, view.bankFilter]
            Self.drawTopTabs(tabs, activeIndex: 1, accent: .amber, into: canvas)
            let countText = view.totalCount > 0 ? "Pigments · \(view.selectedIndex + 1) / \(view.totalCount)" : "Pigments"
            Self.drawText(countText, size: 13.5, y: 224, color: .amber, x: 12, width: 456, bold: true, into: canvas)
            for (i, row) in view.rows.prefix(7).enumerated() {
                let y = CGFloat(195 - 26 * i)
                if row.selected {
                    Self.fillRounded(CGRect(x: 6, y: y - 5, width: 468, height: 24), radius: 5, color: .tabActive, into: canvas)
                    Self.fillRounded(CGRect(x: 8, y: y - 3, width: 4, height: 20), radius: 2, color: .amber, into: canvas)
                }
                Self.drawText(row.name, size: 16, y: y, color: row.selected ? .white : RGB(r: 0.76, g: 0.80, b: 0.86),
                              x: 18, width: 325, bold: row.selected, into: canvas)
                Self.drawText(row.subtitle, size: 12.5, y: y + 2, color: row.selected ? .amber : .textMuted,
                              x: 348, width: 120, into: canvas)
            }
            Self.drawStatusBar(status, panel: 0, fallback: "4D: browse · D2–D4: filter · Push/D8: load", into: canvas)
        } else {
            let tabs = ["Preview", view.autoPreview ? "Auto ●" : "Auto", "Stop", view.canLoad ? "Load ▸" : "Load"]
            Self.drawTopTabs(tabs, activeIndex: view.autoPreview ? 1 : nil, accent: .amber, into: canvas)
            // Preset title & metadata
            Self.drawText(view.presetName, size: 22, y: 214, color: .white, x: 12, width: 456, bold: true, into: canvas)
            let byline = [view.author.isEmpty ? nil : "by " + view.author, view.bank.isEmpty ? nil : view.bank].compactMap { $0 }.joined(separator: "  ·  ")
            Self.drawText(byline, size: 13, y: 194, color: .textMuted, x: 12, width: 456, into: canvas)

            // Tag pills (Types + Characters)
            var tx: CGFloat = 12
            let tags = Array((view.types + view.characters).prefix(5))
            for (ti, tag) in tags.enumerated() {
                let w = min(130, CGFloat(tag.count * 7 + 16))
                if tx + w > 468 { break }
                let isType = ti < view.types.count
                Self.fillRounded(CGRect(x: tx, y: 168, width: w, height: 19), radius: 4, color: isType ? .amber : .blue, alpha: 0.22, into: canvas)
                Self.drawText(tag, size: 11, y: 173, color: isType ? .amber : .blue, x: tx + 4, width: w - 8, bold: true, centered: true, into: canvas)
                tx += w + 6
            }

            // Audio preview waveform box
            Self.fillRounded(CGRect(x: 12, y: 92, width: 456, height: 68), radius: 7, color: .card, into: canvas)
            if let waveform {
                Self.fillColor(.teal, into: canvas)
                for (i, peak) in waveform.peaks.enumerated() {
                    let h = max(2, CGFloat(min(1, peak)) * 54)
                    canvas.fill(CGRect(x: 24 + CGFloat(i) * 4.5, y: 126 - h / 2, width: 3, height: h))
                }
            } else {
                Self.drawText(view.comment.isEmpty ? "Press D5 to audition preset" : view.comment,
                              size: 13, y: 120, color: .textMuted, x: 22, width: 436, centered: true, into: canvas)
            }

            // Preset's 4 custom macro labels preview strip!
            for i in 0..<min(4, view.macroNames.count) {
                let mx = CGFloat(12 + i * 115)
                Self.fillRounded(CGRect(x: mx, y: 58, width: 110, height: 26), radius: 5, color: .tab, into: canvas)
                Self.drawText("M\(i + 1) · " + view.macroNames[i], size: 11.5, y: 66, color: .white,
                              x: mx + 4, width: 102, bold: true, centered: true, into: canvas)
            }

            Self.drawText(view.status, size: 12.5, y: 34, color: .teal, x: 12, width: 456, bold: true, into: canvas)
            Self.drawStatusBar(status, panel: 1, fallback: view.status, into: canvas)
        }
    }
}
