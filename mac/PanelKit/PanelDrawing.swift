import CoreGraphics
import CoreText
import Foundation
import MK3Kit

extension PanelFace {
    // MARK: - Palette & Type

    struct RGB: Equatable {
        let r: CGFloat, g: CGFloat, b: CGFloat
        static let bg = RGB(0x0E0E10)
        static let surface = RGB(0x19191C)
        static let raised = RGB(0x232327)
        static let high = RGB(0x2E2E33)
        static let ring = RGB(0x3E3E44)
        static let meterOff = RGB(0x26262A)
        static let rail = RGB(0x2C2C31)
        static let text = RGB(0xF2F2F3)
        static let secondary = RGB(0xA2A2A8)
        static let tertiary = RGB(0x606067)
        static let onLight = RGB(0x55555C)
        static let play = RGB(0x3FCF6E)
        static let rec = RGB(0xFF5252)
        static let mute = RGB(0xE8B13B)
        static let solo = RGB(0x4EA1FF)
        static let neutralAccent = RGB(0xC4C4CA)
        static let dark = RGB(0x111111)

        init(r: CGFloat, g: CGFloat, b: CGFloat) { self.r = r; self.g = g; self.b = b }
        init(_ hex: Int) {
            r = CGFloat((hex >> 16) & 255) / 255
            g = CGFloat((hex >> 8) & 255) / 255
            b = CGFloat(hex & 255) / 255
        }

        /// Live colour, or the neutral accent when Live reports none.
        static func live(_ hex: Int?) -> RGB {
            guard let hex, hex > 0 else { return .neutralAccent }
            let c = RGB(hex)
            return (c.r + c.g + c.b) < 0.08 ? .neutralAccent : c
        }
        var luminance: CGFloat { 0.299 * r + 0.587 * g + 0.114 * b }
        /// Text colour that reads on top of this fill.
        var foreground: RGB { luminance > 0.55 ? .dark : .text }
        func mixed(into base: RGB, _ amount: CGFloat) -> RGB {
            RGB(r: base.r + (r - base.r) * amount, g: base.g + (g - base.g) * amount, b: base.b + (b - base.b) * amount)
        }
    }

    enum Weight: Int { case medium, semibold, bold
        var trait: CGFloat { [0.23, 0.3, 0.4][rawValue] }
    }

    private final class TextStyle {
        let attributes: [NSAttributedString.Key: Any]
        let ellipsis: CTLine
        init(size: CGFloat, weight: Weight) {
            let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
            let traits = [kCTFontWeightTrait: weight.trait] as CFDictionary
            let descriptor = CTFontDescriptorCreateCopyWithAttributes(
                CTFontCopyFontDescriptor(base), [kCTFontTraitsAttribute: traits] as CFDictionary)
            let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
            attributes = [NSAttributedString.Key(kCTFontAttributeName as String): font,
                          NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]
            ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
        }
        func line(_ text: String) -> CTLine {
            CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        }
    }

    private static let styles = NSCache<NSNumber, TextStyle>()
    private static func style(_ size: CGFloat, _ weight: Weight) -> TextStyle {
        let key = NSNumber(value: Int((size * 10).rounded()) * 4 + weight.rawValue)
        if let style = styles.object(forKey: key) { return style }
        let style = TextStyle(size: size, weight: weight)
        styles.setObject(style, forKey: key)
        return style
    }
}

extension PanelFace {
    // MARK: - Drawing Primitives (top-left coordinates)

    static let H: CGFloat = 272

    /// A rect given from the top of the screen, converted to CoreGraphics' bottom-left space.
    static func box(_ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: x, y: H - top - h, width: w, height: h)
    }

    static func dirty(_ r: CGRect) -> MK3DisplayProtocol.DirtyRect {
        MK3DisplayProtocol.DirtyRect(x: Int(r.minX.rounded(.down))..<Int(r.maxX.rounded(.up)),
                                     y: Int((H - r.maxY).rounded(.down))..<Int((H - r.minY).rounded(.up)))
    }

    static func fill(_ rect: CGRect, _ color: RGB, radius: CGFloat = 0, into c: CGContext) {
        c.setFillColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
        if radius > 0 {
            c.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            c.fillPath()
        } else {
            c.fill(rect)
        }
    }

    static func stroke(_ rect: CGRect, _ color: RGB, radius: CGFloat, width: CGFloat, into c: CGContext) {
        c.setStrokeColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
        c.setLineWidth(width)
        c.addPath(CGPath(roundedRect: rect.insetBy(dx: width / 2, dy: width / 2), cornerWidth: radius, cornerHeight: radius, transform: nil))
        c.strokePath()
    }

    enum Align { case left, center, right }

    /// Draws one line of text with its baseline `baseline` points from the top of the screen.
    @discardableResult
    static func text(_ string: String, _ x: CGFloat, _ baseline: CGFloat, size: CGFloat = 13,
                             weight: Weight = .semibold, color: RGB = .text, width: CGFloat = 456,
                             align: Align = .left, into c: CGContext) -> CGFloat {
        guard !string.isEmpty else { return 0 }
        let style = Self.style(size, weight)
        let original = style.line(liveName(string))
        let measured = CGFloat(CTLineGetTypographicBounds(original, nil, nil, nil))
        let line = measured > width ? CTLineCreateTruncatedLine(original, Double(width), .end, style.ellipsis) ?? original : original
        let drawn = min(measured, width)
        let originX: CGFloat
        switch align {
        case .left: originX = x
        case .center: originX = x - drawn / 2
        case .right: originX = x - drawn
        }
        c.setFillColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
        c.textPosition = CGPoint(x: originX, y: H - baseline)
        CTLineDraw(line, c)
        return drawn
    }

    static func measure(_ string: String, size: CGFloat, weight: Weight) -> CGFloat {
        CGFloat(CTLineGetTypographicBounds(style(size, weight).line(liveName(string)), nil, nil, nil))
    }

    private static let numberedName = try! NSRegularExpression(pattern: #"(^|[\s(·→›,])(\d{1,3}|[A-L])-(?=\p{L})"#)

    /// Track names as Live shows them: "1-Drums" and the return "A-Reverb" read "1 Drums" and "A Reverb".
    static func liveName(_ string: String) -> String {
        guard string.contains("-") else { return string }
        return numberedName.stringByReplacingMatches(in: string, range: NSRange(string.startIndex..., in: string),
                                                     withTemplate: "$1$2 ")
    }

    /// Breaks text into lines no wider than `width`, preferring the `·` clause breaks, then spaces.
    static func wrap(_ string: String, width: CGFloat, size: CGFloat, weight: Weight) -> [String] {
        func fits(_ s: String) -> Bool { measure(s, size: size, weight: weight) <= width }
        guard !fits(string) else { return [string] }
        var lines = [String]()
        var current = ""
        func push(_ piece: String, separator: String) {
            let joined = current.isEmpty ? piece : current + separator + piece
            if fits(joined) { current = joined; return }
            if !current.isEmpty { lines.append(current) }
            current = piece
        }
        for clause in string.components(separatedBy: " · ") {
            if fits(clause) { push(clause, separator: " · "); continue }
            if !current.isEmpty { lines.append(current); current = "" }
            for word in clause.split(separator: " ").map(String.init) { push(word, separator: " ") }
        }
        if !current.isEmpty { lines.append(current) }
        return lines
    }

    // MARK: - Shared Chrome

    /// Labels for the four screen buttons above this display. The active ones are inverted.
    static func drawButtons(_ labels: [String], active: Set<Int>, into c: CGContext) {
        for col in 0..<min(4, labels.count) where !labels[col].isEmpty {
            let x = CGFloat(col * 120)
            if active.contains(col) {
                fill(box(x + 6, 4, 108, 22), .text, radius: 5, into: c)
                text(labels[col], x + 60, 20, size: 13, weight: .semibold, color: .bg, width: 100, align: .center, into: c)
            } else {
                text(labels[col], x + 60, 20, size: 13, weight: .medium, color: .secondary, width: 100, align: .center, into: c)
            }
        }
    }

    static func drawTitle(_ title: String, detail: String = "", into c: CGContext) {
        let detailWidth = detail.isEmpty ? 0 : min(200, measure(detail, size: 13, weight: .medium))
        text(detail, 468, 52, size: 13, weight: .medium, color: .secondary, width: 200, align: .right, into: c)
        text(title, 12, 52, size: 17, weight: .semibold, width: 456 - detailWidth - (detail.isEmpty ? 0 : 16), into: c)
    }

    /// Bottom line. Left display: what the pads are playing. Right display: transport.
    /// Only states that are switched on are named. `omit` drops tokens the page already shows itself;
    /// `showsTrack: false` leaves the track name out when the page's title is that name.
    static func drawStatus(_ status: StatusContext?, panel: Int, omit: Set<String> = [], showsTrack: Bool = true,
                                   into c: CGContext) {
        guard let s = status else { return }
        fill(box(0, 247, 480, 1), .high, into: c)
        if panel == 0 {
            var right = [s.padMode]
            if let r = s.noteRepeat {
                right.append((r.arp == nil ? "Repeat " : "Arp ") + r.rateLabel + (r.latched ? " latched" : ""))
            }
            if !s.masterMode.isEmpty { right.append("Encoder: " + s.masterMode) }
            let rightText = right.joined(separator: "   ")
            let used = text(rightText, 470, 265, size: 13, weight: .medium, color: .secondary, width: showsTrack ? 260 : 456,
                            align: .right, into: c)
            if showsTrack {
                fill(box(10, 256, 9, 9), RGB.live(s.trackColor), radius: 2, into: c)
                text(s.trackName.isEmpty ? "Live" : s.trackName, 26, 265, size: 13, weight: .semibold, width: 430 - used, into: c)
            }
            return
        }
        // Keep the active view visible even during messages and performance recording.
        let badge = s.arranger ? "ARR" : "SES"
        fill(box(432, 251, 40, 18), s.arranger ? .solo : .play, radius: 4, into: c)
        text(badge, 452, 265, size: 12, weight: .semibold, color: .bg, align: .center, into: c)
        if let toast = s.toast, !toast.isEmpty {
            // A toast is brief, so it wins over the take label; a red dot keeps recording visible meanwhile.
            // A long one takes a second line rather than losing its end, which is often the instruction.
            let lines = Array(wrap(toast, width: 384, size: 13, weight: .semibold).prefix(2))
            let top: CGFloat = lines.count > 1 ? 229 : 251
            if lines.count > 1 { fill(box(0, top - 4, 480, 247 - top + 4), .bg, into: c) }
            fill(box(6, top, 418, 270 - top), .raised, radius: 5, into: c)
            if s.recordLabel != nil || s.recording { text("●", 12, 265, size: 11, weight: .semibold, color: .rec, into: c) }
            for (i, line) in lines.enumerated() {
                text(line, 215, 265 - CGFloat(lines.count - 1 - i) * 19, size: 13, weight: .semibold, width: 384,
                     align: .center, into: c)
            }
        } else {
            let destination = s.arrangementRecord ? "ARR" : "SES"
            let state: (String, String, RGB) = s.recordLabel.map { ("●", destination + " " + $0, RGB.rec) } ?? (s.recording ? ("●", destination + " REC", .rec)
                : s.playing ? ("▶", "Playing", .play) : ("■", "Stopped", .secondary))
            text(state.0, 12, 265, size: 11, weight: .semibold, color: state.2, into: c)
            let labelWidth = max(80, measure(state.1, size: 13, weight: .semibold) + 4)
            text(state.1, 26, 265, size: 13, weight: .semibold, color: state.2 == .secondary ? .secondary : .text, width: 200, into: c)
            text(String(format: "%g BPM", (s.tempo * 10).rounded() / 10), 30 + min(200, labelWidth), 265, size: 13, weight: .semibold, width: 90, into: c)
            var tokens = [(String, RGB)]()
            if s.arranger {
                if s.backToArranger { tokens.append(("Back to Arrangement", .mute)) }
                tokens.append((s.layering ? "Layer" : "Replace", s.layering ? .secondary : .mute))
                if s.punchIn || s.punchOut { tokens.append(("Punch", .solo)) }
                if s.canCaptureMidi && !s.recording { tokens.append(("Capture", .play)) }
            }
            if s.metronome { tokens.append(("Metronome", .secondary)) }
            if s.autoArm { tokens.append(("Auto-arm", .secondary)) }
            if s.deviceLocked { tokens.append(("Locked", .secondary)) }
            if s.stripMode != "Pitch" { tokens.append(("Strip: " + s.stripMode, .secondary)) }
            // Tokens are in priority order: the first ones claim the room, and what doesn't fit is dropped from the end.
            var shown = [(String, RGB, CGFloat)]()
            var room: CGFloat = 422 - (30 + min(200, labelWidth) + 90)
            for (token, color) in tokens where !omit.contains(token) {
                let w = measure(token, size: 13, weight: color == .secondary ? .medium : .semibold)
                guard w <= room else { continue }
                shown.append((token, color, w))
                room -= w + 12
            }
            var rightX: CGFloat = 422
            for (token, color, w) in shown.reversed() {
                text(token, rightX, 265, size: 13, weight: color == .secondary ? .medium : .semibold,
                     color: color, width: w + 2, align: .right, into: c)
                rightX -= w + 12
            }
        }
    }

    /// Screen-button labels while Note Repeat is on. Left: divisions. Right: triplet and arp style, or latch.
    private static func repeatButtons(_ r: NoteRepeatStatus, panel: Int) -> ([String], Set<Int>) {
        if panel == 0 { return (NoteRepeatStatus.divisions, [r.division]) }
        if let arp = r.arp {
            var active: Set<Int> = r.triplet ? [0] : []
            if let i = NoteRepeatStatus.arpStyles.firstIndex(of: arp) { active.insert(i + 1) }
            return (["Triplet"] + NoteRepeatStatus.arpStyles, active)
        }
        var active: Set<Int> = r.triplet ? [0] : []
        if r.latched { active.insert(3) }
        return (["Triplet", "", "", "Latch"], active)
    }

    static func drawSoftKeys(_ labels: [String], active: Set<Int>, panel: Int, repeatState: NoteRepeatStatus? = nil,
                             local: Bool = false, into c: CGContext) {
        if let repeatState {
            let buttons = repeatButtons(repeatState, panel: panel)
            drawButtons(buttons.0, active: buttons.1, into: c)
        } else {
            let start = local ? 0 : panel * 4
            let selected = Set(active.filter { (start..<start + 4).contains($0) }.map { $0 - start })
            drawButtons(Array(labels.dropFirst(start).prefix(4)), active: selected, into: c)
        }
    }

    /// Draws one dial: a track and a value arc. `bipolar` fills from the middle.
    static func drawDial(center: CGPoint, radius: CGFloat, norm: Double, bipolar: Bool, accent: RGB,
                                 track: RGB, width: CGFloat, into c: CGContext) {
        let start: CGFloat = 5 * .pi / 4, sweep: CGFloat = 3 * .pi / 2
        let n = max(0, min(1, CGFloat(norm)))
        let value = start - n * sweep
        c.saveGState()
        c.setLineCap(.round)
        c.setLineWidth(width)
        c.setStrokeColor(red: track.r, green: track.g, blue: track.b, alpha: 1)
        c.addArc(center: center, radius: radius, startAngle: start, endAngle: start - sweep, clockwise: true)
        c.strokePath()
        c.setStrokeColor(red: accent.r, green: accent.g, blue: accent.b, alpha: 1)
        if bipolar {
            if abs(n - 0.5) > 0.005 {
                c.addArc(center: center, radius: radius, startAngle: .pi / 2, endAngle: value, clockwise: n > 0.5)
                c.strokePath()
            }
        } else if n > 0.005 {
            c.addArc(center: center, radius: radius, startAngle: start, endAngle: value, clockwise: true)
            c.strokePath()
        }
        c.restoreGState()
    }

    // MARK: - Knob

    static func drawKnob(col: Int, row: ControlPage.Row?, accent: RGB, touched: Bool, into c: CGContext) {
        // Flat until touched: the card is the one thing that changes, and an empty slot draws nothing.
        let card = box(CGFloat(col * 120 + 4), 64, 112, 176)
        guard let row, !row.label.isEmpty else { return }
        if touched { fill(card, .high, radius: 8, into: c) }
        let disabled = row.disabled == true
        let cx = card.midX
        let marker = row.automation == 1 ? "● " : row.automation == 2 ? "○ " : ""
        text(marker + row.label, cx, 88, size: 13, weight: touched ? .semibold : .medium,
             color: touched ? .text : .secondary, width: 100, align: .center, into: c)

        let center = CGPoint(x: cx, y: H - 152)
        drawDial(center: center, radius: 32, norm: row.norm ?? 0, bipolar: row.bipolar == true,
                 accent: disabled ? .tertiary : accent, track: touched ? .ring : .high, width: 5, into: c)
        text(row.value, cx, 222, size: touched ? 20 : 17, weight: .semibold,
             color: disabled ? .tertiary : .text, width: 104, align: .center, into: c)
    }
}

extension PanelFace {
    // MARK: - SHIFT legend

    /// What each button does on this page: the first half on the left display, the rest on the right.
    static func drawLegend(_ lines: [LegendLine], panel: Int, into c: CGContext) {
        // Long actions wrap at their `·` clauses instead of ending mid-word. Rows fill the left display, then the
        // right; an entry never splits across the two, and what doesn't fit drops off the end (least important).
        let perPanel = 13
        var pages: [[(String, String)]] = [[], []]
        var page = 0
        for line in lines {
            let wrapped = wrap(line.action, width: 334, size: 12, weight: .medium)
            if pages[page].count + wrapped.count > perPanel {
                page += 1
                guard page < pages.count else { break }
            }
            guard wrapped.count <= perPanel else { continue }
            for (i, part) in wrapped.enumerated() { pages[page].append((i == 0 ? line.button : "", part)) }
        }
        text(panel == 0 ? "⇧ = with SHIFT" : "", 12, 20, size: 13, weight: .semibold, color: .secondary, into: c)
        for (i, row) in pages[min(panel, 1)].enumerated() {
            let baseline = 42 + CGFloat(i) * 17.5
            text(row.0, 12, baseline, size: 12, weight: .semibold, width: 118, into: c)
            text(row.1, 136, baseline, size: 12, weight: .medium, color: .secondary, width: 334, into: c)
        }
    }
}
