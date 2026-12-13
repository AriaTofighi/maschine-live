import CoreGraphics
import CoreText
import Foundation
import MK3Kit
import PadKit

/// Content of one 480 × 272 panel. The desktop preview and USB encoding share a single CoreGraphics canvas.
///
/// Layout, top to bottom: screen-button labels (0–30), title line (baseline 52), content (64–240),
/// status line (248–272). Colour carries Live's meaning only: track and clip colours, green for
/// playing, red for recording, amber for muted, blue for solo. The selected track's colour is the
/// one accent, used for value arcs and bars.
public enum PanelFace: Equatable {
    case takeCue(title: String, value: String, recording: Bool, accentBeat: Bool)
    case waiting(String, frame: Int? = nil)
    case track(name: String, tempo: Double, status: StatusContext? = nil)
    case transport(playing: Bool, volume: String, status: StatusContext? = nil)
    case clipView(ClipViewData?, playhead: Double?, heldPitches: [UInt8], softLabels: [String], softActive: Set<Int>, status: StatusContext?)
    case controls(ControlPage, panel: Int, status: StatusContext? = nil)
    case browser(ControlPage, detail: Bool, waveform: Waveform?, status: StatusContext? = nil)
    case pigmentsBrowser(PigmentsBrowserView, detail: Bool, waveform: Waveform?, status: StatusContext? = nil)
    /// The Device page while the focused device is a Pigments: panel 0 navigates, panel 1 holds the eight knobs.
    case pigmentsEditor(PigmentsEditorView, panel: Int, status: StatusContext? = nil)
    case drums(DrumLayout, selectedIndex: Int? = nil, status: StatusContext? = nil)
    case drumDetail(pad: DrumLayout.Pad?, editTrack: String, tempo: Double, playing: Bool, volume: String,
                    recordTarget: String, status: StatusContext? = nil)
    case patternHUD(PatternHUD, panel: Int, status: StatusContext? = nil)
    case marker(panel: Int, frame: Int)

    public struct PatternHUD: Equatable {
        public let startBar: Int
        public let endBar: Int
        public let lengthBars: Double
        public let loopStart: Double
        public let loopLength: Double
        public let bar: Double
        public var playhead: Double
        public var playheadLabel: String
        public let looping: Bool
        public let overdub: Bool
        public let punchIn: Bool
        public let punchOut: Bool
        public let cues: [ArrangeData.Cue]

        public init(startBar: Int, endBar: Int, lengthBars: Double, loopStart: Double, loopLength: Double,
                    bar: Double, playhead: Double, playheadLabel: String, looping: Bool, overdub: Bool,
                    punchIn: Bool, punchOut: Bool, cues: [ArrangeData.Cue] = []) {
            self.startBar = startBar
            self.endBar = endBar
            self.lengthBars = lengthBars
            self.loopStart = loopStart
            self.loopLength = loopLength
            self.bar = bar
            self.playhead = playhead
            self.playheadLabel = playheadLabel
            self.looping = looping
            self.overdub = overdub
            self.punchIn = punchIn
            self.punchOut = punchOut
            self.cues = cues
        }

        /// The ruler on the left display: a window of at least 16 bars around the loop.
        var ruler: (start: Double, span: Double) {
            let barLen = max(1.0, bar)
            let spanBars = max(16.0, ceil(max(lengthBars, 8.0) / 8.0) * 16.0)
            let center = loopStart + loopLength / 2
            return (max(0.0, floor((center / barLen - spanBars / 2) / 4.0) * 4.0 * barLen), spanBars * barLen)
        }

        func rulerX(_ beat: Double) -> CGFloat {
            let r = ruler
            return 20 + CGFloat((beat - r.start) / r.span) * 440
        }

        /// The playhead's column on the ruler, or nil off it.
        public var playheadColumn: Int? {
            let x = rulerX(playhead)
            return x >= 20 && x <= 460 ? Int(x) : nil
        }
    }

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

    private static func activeEqual(_ a: [Int]?, _ b: [Int]?, panel: Int) -> Bool {
        let range = (panel * 4)..<(panel * 4 + 4)
        return Set((a ?? []).filter(range.contains)) == Set((b ?? []).filter(range.contains))
    }

    /// Overlays drawn on top of any face: a held modifier's button menu and the SHIFT legend.
    private static func chromeEqual(_ a: StatusContext?, _ b: StatusContext?) -> Bool {
        a?.buttonMenu == b?.buttonMenu && a?.legend == b?.legend
    }

    private var status: StatusContext? {
        switch self {
        case .takeCue, .waiting, .marker: return nil
        case let .track(_, _, s), let .transport(_, _, s), let .controls(_, _, s), let .browser(_, _, _, s),
             let .pigmentsBrowser(_, _, _, s), let .drums(_, _, s), let .pigmentsEditor(_, _, s),
             let .patternHUD(_, _, s): return s
        case let .clipView(_, _, _, _, _, s), let .drumDetail(_, _, _, _, _, _, s): return s
        }
    }

    /// Which display this face is drawn on: 0 is the left one.
    private var panel: Int {
        switch self {
        case .track, .drums, .waiting: return 0
        case .takeCue, .transport, .drumDetail, .clipView: return 1
        case let .controls(_, panel, _), let .pigmentsEditor(_, panel, _), let .patternHUD(_, panel, _): return panel
        case let .browser(_, detail, _, _), let .pigmentsBrowser(_, detail, _, _): return detail ? 1 : 0
        case let .marker(panel, _): return panel
        }
    }

    private static func statusEqualForPanel(_ a: StatusContext?, _ b: StatusContext?, panel: Int) -> Bool {
        if a == nil && b == nil { return true }
        guard let a, let b else { return false }
        let range = (panel * 4)..<(panel * 4 + 4)
        if a.touchedKnobs.filter(range.contains) != b.touchedKnobs.filter(range.contains) ||
            a.noteRepeat != b.noteRepeat || a.trackColor != b.trackColor ||
            a.arrangeHudActive != b.arrangeHudActive || !chromeEqual(a, b) { return false }
        if panel == 0 {
            return a.trackName == b.trackName && a.padMode == b.padMode && a.masterMode == b.masterMode
        }
        return a.playing == b.playing && a.recording == b.recording && a.tempo == b.tempo &&
            a.metronome == b.metronome && a.autoArm == b.autoArm &&
            a.deviceLocked == b.deviceLocked && a.stripMode == b.stripMode &&
            a.arranger == b.arranger && a.layering == b.layering &&
            a.punchIn == b.punchIn && a.punchOut == b.punchOut &&
            a.backToArranger == b.backToArranger && a.canCaptureMidi == b.canCaptureMidi &&
            a.toast == b.toast && a.canMakePlayable == b.canMakePlayable && a.recordLabel == b.recordLabel &&
            a.knobScope == b.knobScope && a.drumClipAvailable == b.drumClipAvailable
    }

    private static func effectiveSelection(_ layout: DrumLayout, override: Int?) -> Int? {
        if let override, layout.pads.indices.contains(override) { return override }
        return layout.pads.firstIndex(where: \.selected)
    }

    private static func drumsContentEqual(_ a: DrumLayout, _ b: DrumLayout) -> Bool {
        guard a.target == b.target, a.layoutTrack == b.layoutTrack, a.pads.count == b.pads.count else { return false }
        for (lhs, rhs) in zip(a.pads.prefix(16), b.pads.prefix(16)) {
            if lhs.note != rhs.note || lhs.name != rhs.name || lhs.occupied != rhs.occupied ||
               lhs.muted != rhs.muted || lhs.solo != rhs.solo {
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
            let shared = a.mode == b.mode && a.title == b.title && a.subtitle == b.subtitle &&
                Self.panelSliceEqual(a.softLabels, b.softLabels, start: start, count: 4) &&
                Self.activeEqual(a.softActive, b.softActive, panel: panel)
            guard shared else { return false }
            if (a.workspace == "Events" || a.workspace == "Automation") && a.workspace == b.workspace {
                var x = a, y = b
                x.eventsColumn = nil; y.eventsColumn = nil
                x.playheadClock = nil; y.playheadClock = nil
                let hasA = Self.hasStudioPlayhead(a, panel: panel)
                let hasB = Self.hasStudioPlayhead(b, panel: panel)
                return x == y && hasA == hasB &&
                    (!hasA || Self.eventsPlayhead(a.eventsColumn, panel: panel) == Self.eventsPlayhead(b.eventsColumn, panel: panel))
            }
            if a.workspace != nil || b.workspace != nil { return a == b }
            if a.mode == "Arrange" {
                let hudOn = stA?.arrangeHudActive == true || stB?.arrangeHudActive == true
                return (a.arrange?.rendersContent(as: b.arrange, includeKnobs: hudOn) ?? (b.arrange == nil)) &&
                    (!hudOn || a.arrangePlayheadLabel == b.arrangePlayheadLabel) &&
                    Self.arrangementPlayhead(a.arrangementColumn, panel: panel, wide: a.arrange?.wide == true) ==
                        Self.arrangementPlayhead(b.arrangementColumn, panel: panel, wide: b.arrange?.wide == true)
            }
            if ["Keys", "Chords"].contains(a.mode) { return panel == 1 || a.pads == b.pads && a.lights == b.lights }
            if a.mode == "Step" {
                if panel == 0 {
                    return a.pads == b.pads && a.lights == b.lights && a.velocities == b.velocities && a.stepPlayhead == b.stepPlayhead
                }
                return a.rows == b.rows && a.footer == b.footer
            }
            return a.footer == b.footer && a.activeBank == b.activeBank && a.deviceLocked == b.deviceLocked &&
                a.inRack == b.inRack && a.deviceChain == b.deviceChain && a.activeDevice == b.activeDevice &&
                a.banks?.count == b.banks?.count &&
                Self.panelSliceEqual(a.columns, b.columns, start: panel * 2, count: 2) &&
                Self.panelSliceEqual(a.columnColors, b.columnColors, start: panel * 2, count: 2) &&
                Self.panelGridEqual(a.pads, b.pads, panel: panel) &&
                Self.panelGridEqual(a.lights, b.lights, panel: panel) &&
                Self.panelGridEqual(a.padColors, b.padColors, panel: panel) &&
                Self.panelSliceEqual(a.rows, b.rows, start: start, count: 4)
        }
        if case let .drums(a, selA, stA) = self, case let .drums(b, selB, stB) = previous {
            return Self.effectiveSelection(a, override: selA) == Self.effectiveSelection(b, override: selB) &&
                Self.drumsContentEqual(a, b) && stA?.noteRepeat == stB?.noteRepeat && Self.chromeEqual(stA, stB)
        }
        if case let .patternHUD(a, panel, st) = self, case let .patternHUD(b, oldPanel, s) = previous, panel == oldPanel {
            // The left display draws the playhead on the ruler; the right one only names its bar and beat.
            guard Self.patternHUDStatusEqual(st, s, panel: panel) else { return false }
            var x = a
            x.playhead = b.playhead
            if panel == 0 { x.playheadLabel = b.playheadLabel }
            return x == b && (panel == 1 || a.playheadColumn == b.playheadColumn)
        }
        if case let .clipView(a, beat, held, labels, active, st) = self,
           case let .clipView(b, oldBeat, oldHeld, l, ac, s) = previous {
            return (a?.rendersContent(as: b) ?? (b == nil)) && a?.column(at: beat) == b?.column(at: oldBeat) &&
                (a?.showsRecording != true || held == oldHeld) && labels == l && active == ac &&
                Self.statusEqualForPanel(st, s, panel: 1)
        }
        return self == previous
    }

    // MARK: - Drawing Primitives (top-left coordinates)

    static let H: CGFloat = 272

    /// A rect given from the top of the screen, converted to CoreGraphics' bottom-left space.
    static func box(_ x: CGFloat, _ top: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect {
        CGRect(x: x, y: H - top - h, width: w, height: h)
    }

    private static func dirty(_ r: CGRect) -> MK3DisplayProtocol.DirtyRect {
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
    private static func drawButtons(_ labels: [String], active: Set<Int>, into c: CGContext) {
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

    private static func drawTitle(_ title: String, detail: String = "", into c: CGContext) {
        let detailWidth = detail.isEmpty ? 0 : min(200, measure(detail, size: 13, weight: .medium))
        text(detail, 468, 52, size: 13, weight: .medium, color: .secondary, width: 200, align: .right, into: c)
        text(title, 12, 52, size: 17, weight: .semibold, width: 456 - detailWidth - (detail.isEmpty ? 0 : 16), into: c)
    }

    /// Bottom line. Left display: what the pads are playing. Right display: transport.
    /// Only states that are switched on are named. `omit` drops tokens the page already shows itself;
    /// `showsTrack: false` leaves the track name out when the page's title is that name.
    private static func drawStatus(_ status: StatusContext?, panel: Int, omit: Set<String> = [], showsTrack: Bool = true,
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
        } else if let toast = s.toast, !toast.isEmpty {
            // A toast is brief, so it wins over the take label; a red dot keeps recording visible meanwhile.
            // A long one takes a second line rather than losing its end, which is often the instruction.
            let lines = Array(wrap(toast, width: 430, size: 13, weight: .semibold).prefix(2))
            let top: CGFloat = lines.count > 1 ? 229 : 251
            if lines.count > 1 { fill(box(0, top - 4, 480, 247 - top + 4), .bg, into: c) }
            fill(box(6, top, 468, 270 - top), .raised, radius: 5, into: c)
            if s.recordLabel != nil || s.recording { text("●", 12, 265, size: 11, weight: .semibold, color: .rec, into: c) }
            for (i, line) in lines.enumerated() {
                text(line, 240, 265 - CGFloat(lines.count - 1 - i) * 19, size: 13, weight: .semibold, width: 430,
                     align: .center, into: c)
            }
        } else {
            let state: (String, String, RGB) = s.recordLabel.map { ("●", $0, RGB.rec) } ?? (s.recording ? ("●", "Recording", .rec)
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
            var room: CGFloat = 470 - 200
            for (token, color) in tokens where !omit.contains(token) {
                let w = measure(token, size: 13, weight: color == .secondary ? .medium : .semibold)
                guard w <= room else { continue }
                shown.append((token, color, w))
                room -= w + 12
            }
            var rightX: CGFloat = 470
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

    private static func drawPageButtons(_ page: ControlPage, panel: Int, status: StatusContext?, into c: CGContext) {
        if let r = status?.noteRepeat {
            let (labels, active) = repeatButtons(r, panel: panel)
            drawButtons(labels, active: active, into: c)
            return
        }
        let labels = Array((page.softLabels ?? []).dropFirst(panel * 4).prefix(4))
        let active = Set((page.softActive ?? []).filter { $0 / 4 == panel }.map { $0 % 4 })
        drawButtons(labels, active: active, into: c)
    }

    // MARK: - Knob

    private static func drawKnob(col: Int, row: ControlPage.Row?, accent: RGB, touched: Bool, into c: CGContext) {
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
        let radius: CGFloat = 32
        // CoreGraphics angles run counter-clockwise from 3 o'clock; the dial runs clockwise 7:30 → 4:30.
        let start: CGFloat = 5 * .pi / 4, sweep: CGFloat = 3 * .pi / 2
        let norm = max(0, min(1, CGFloat(row.norm ?? 0)))
        let value = start - norm * sweep
        c.saveGState()
        c.setLineCap(.round)
        c.setLineWidth(5)
        let ring: RGB = touched ? .ring : .high
        c.setStrokeColor(red: ring.r, green: ring.g, blue: ring.b, alpha: 1)
        c.addArc(center: center, radius: radius, startAngle: start, endAngle: start - sweep, clockwise: true)
        c.strokePath()
        let arc: RGB = disabled ? .tertiary : accent
        c.setStrokeColor(red: arc.r, green: arc.g, blue: arc.b, alpha: 1)
        if row.bipolar == true {
            let middle: CGFloat = .pi / 2
            if abs(norm - 0.5) > 0.005 {
                c.addArc(center: center, radius: radius, startAngle: middle, endAngle: value, clockwise: norm > 0.5)
                c.strokePath()
            }
        } else if norm > 0.005 {
            c.addArc(center: center, radius: radius, startAngle: start, endAngle: value, clockwise: true)
            c.strokePath()
        }
        c.restoreGState()
        text(row.value, cx, 222, size: touched ? 20 : 17, weight: .semibold,
             color: disabled ? .tertiary : .text, width: 104, align: .center, into: c)
    }

    // MARK: - Mixer

    private static func mixerMeterRect(col: Int) -> CGRect { box(CGFloat(col * 120 + 26), 74, 6, 120) }

    private static func drawMeter(_ level: Int?, col: Int, into c: CGContext) {
        let area = mixerMeterRect(col: col)
        // Live sends 0–8; draw 12 segments.
        let lit = Int((Double(max(0, min(8, level ?? 0))) * 1.5).rounded())
        fill(area, .surface, into: c)
        for s in 0..<12 {
            let color: RGB = s < lit ? (s >= 11 ? .rec : s >= 8 ? .mute : .play) : .meterOff
            fill(CGRect(x: area.minX, y: area.minY + CGFloat(s) * 10, width: area.width, height: 8), color, into: c)
        }
    }

    private static func mixerCardColor(_ row: ControlPage.Row, touched: Bool) -> RGB {
        touched ? .high : row.selected == true ? .raised : .surface
    }

    private func renderMeterChanges(after previous: PanelFace?, into canvas: CGContext) -> [MK3DisplayProtocol.DirtyRect]? {
        guard case let .controls(page, panel, stA) = self, page.mode == "Mixer",
              case let .controls(old, oldPanel, stB) = previous, oldPanel == panel, old.mode == "Mixer",
              Self.statusEqualForPanel(stA, stB, panel: panel),
              let rows = page.rows, let prior = old.rows, rows.count == prior.count else { return nil }
        var comparable = old
        comparable.applyMeters(rows.map { $0.meter ?? 0 }, generation: page.generation)
        guard rendersSame(as: .controls(comparable, panel: panel, status: stB)) else { return nil }
        var regions = [MK3DisplayProtocol.DirtyRect]()
        for index in rows.indices where index / 4 == panel && rows[index].meter != prior[index].meter {
            let col = index % 4
            let touched = stA?.touchedKnobs.contains(index) == true
            let area = Self.mixerMeterRect(col: col)
            Self.fill(area, Self.mixerCardColor(rows[index], touched: touched), into: canvas)
            Self.drawMeter(rows[index].meter, col: col, into: canvas)
            regions.append(Self.dirty(area))
        }
        return regions
    }

    // MARK: - Drums

    private static func drumPadRect(_ index: Int) -> CGRect {
        box(CGFloat((index % 4) * 120 + 4), CGFloat(34 + (3 - index / 4) * 53), 112, 48)
    }

    private static func noteName(_ note: UInt8) -> String {
        ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"][Int(note) % 12] + String(Int(note) / 12 - 2)
    }

    private static func drawDrumPad(_ index: Int, _ pad: DrumLayout.Pad, selected: Bool, into c: CGContext) {
        let r = drumPadRect(index)
        fill(r.insetBy(dx: -1, dy: -1), .bg, into: c)
        fill(r, selected ? .text : pad.occupied ? .raised : .surface, radius: 6, into: c)
        let top = H - r.maxY
        let name: RGB = selected ? .bg : pad.occupied ? (pad.muted ? .tertiary : .text) : .tertiary
        text(pad.occupied ? pad.name : "Empty", r.minX + 10, top + 22, size: 15,
             weight: pad.occupied ? .semibold : .medium, color: name, width: 92, into: c)
        // The grid reads as names: the note only helps while building a kit, so only empty pads show it.
        if !pad.occupied {
            text(noteName(pad.note), r.minX + 10, top + 39, size: 11.5, weight: .medium,
                 color: selected ? .onLight : .tertiary, width: 60, into: c)
        }
        let flag = pad.solo ? ("Solo", RGB.solo) : pad.muted ? ("Muted", RGB.mute) : nil
        if let flag {
            text(flag.0, r.minX + 10, top + 39, size: 11.5, weight: .semibold, color: flag.1, width: 92, into: c)
        }
    }

    private static let drumButtons = ["Undo", "Redo", "Capture", "Quantize"]

    private func renderDrumSelectionChanges(after previous: PanelFace?, into canvas: CGContext) -> [MK3DisplayProtocol.DirtyRect]? {
        guard case let .drums(layout, sel, st) = self,
              case let .drums(oldLayout, oldSel, oldSt) = previous,
              st?.noteRepeat == oldSt?.noteRepeat, Self.chromeEqual(st, oldSt),
              Self.drumsContentEqual(layout, oldLayout) else { return nil }
        let oldIndex = Self.effectiveSelection(oldLayout, override: oldSel)
        let newIndex = Self.effectiveSelection(layout, override: sel)
        guard oldIndex != newIndex else { return [] }
        var regions = [MK3DisplayProtocol.DirtyRect]()
        for (index, selected) in [(oldIndex, false), (newIndex, true)] {
            guard let index, index < 16, layout.pads.indices.contains(index) else { continue }
            Self.drawDrumPad(index, layout.pads[index], selected: selected, into: canvas)
            regions.append(Self.dirty(Self.drumPadRect(index).insetBy(dx: -1, dy: -1)))
        }
        return regions
    }

    private static let drumHeaderBand = box(0, 30, 480, 86) // stops above the divider at 118

    private static func drawDrumHeader(_ pad: DrumLayout.Pad?, into c: CGContext) {
        if let pad {
            text(noteName(pad.note) + " · \(pad.note)", 12, 52, size: 13, weight: .medium, color: .secondary, into: c)
            text(pad.occupied ? pad.name : "Empty pad", 12, 96, size: 36, weight: .bold, color: pad.occupied ? .text : .secondary, into: c)
        } else {
            text("No pad selected", 12, 96, size: 36, weight: .bold, color: .secondary, into: c)
        }
    }

    private func renderDrumDetailChanges(after previous: PanelFace?, into canvas: CGContext) -> Range<Int>? {
        guard case let .drumDetail(pad, editTrack, tempo, playing, volume, recordTarget, status) = self,
              case let .drumDetail(oldPad, oldEditTrack, oldTempo, oldPlaying, oldVolume, oldRecordTarget, oldStatus) = previous,
              editTrack == oldEditTrack, tempo == oldTempo, playing == oldPlaying, volume == oldVolume,
              recordTarget == oldRecordTarget, status == oldStatus else { return nil }
        guard pad != oldPad else { return 0..<0 }
        Self.fill(Self.drumHeaderBand, .bg, into: canvas)
        Self.drawDrumHeader(pad, into: canvas)
        return Self.dirty(Self.drumHeaderBand).y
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
        if let regions = renderPigmentsChanges(after: previous, into: canvas) { return regions }
        if let regions = renderPlayheadChange(after: previous, into: canvas) { return regions }
        if let regions = renderMeterChanges(after: previous, into: canvas) { return regions }
        if let rows = renderDrumDetailChanges(after: previous, into: canvas) {
            return rows.isEmpty ? [] : [MK3DisplayProtocol.DirtyRect(x: 0..<canvas.width, y: rows)]
        }
        if let regions = renderDrumSelectionChanges(after: previous, into: canvas) { return regions }

        let full = [MK3DisplayProtocol.DirtyRect(x: 0..<canvas.width, y: 0..<canvas.height)]
        let bounds = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        Self.fill(bounds, .bg, into: canvas)
        let c = canvas
        if let legend = status?.legend {
            Self.drawLegend(legend, panel: panel, into: c)
            return full
        }
        defer {
            if let menu = status?.buttonMenu {
                Self.fill(Self.box(0, 0, 480, 30), .bg, into: c)
                let start = panel * 4
                let labels = Array(menu.labels.dropFirst(start).prefix(4))
                Self.drawButtons(labels, active: Set(menu.active.filter { (start..<start + 4).contains($0) }.map { $0 - start }), into: c)
            }
        }

        switch self {
        case let .waiting(message, frame):
            if let frame, let animation = WaitingAnimation.current, animation.frames.indices.contains(frame) {
                c.draw(animation.frames[frame], in: bounds)
            }
            Self.text("Maschine Live", 240, 120, size: 14, weight: .medium, color: .secondary, align: .center, into: c)
            Self.text(message, 240, 156, size: 26, weight: .bold, width: 440, align: .center, into: c)

        case let .track(name, _, status):
            Self.drawDrumModeButtons(status, panel: 0, into: c)
            Self.fill(Self.box(24, 112, 14, 14), RGB.live(status?.trackColor), radius: 3, into: c)
            Self.text(name, 48, 128, size: 34, weight: .bold, width: 410, into: c)
            Self.text("No Drum Rack", 48, 160, size: 15, weight: .medium, color: .secondary, width: 410, into: c)
            Self.drawStatus(status, panel: 0, showsTrack: false, into: c)

        case let .transport(_, volume, status):
            Self.drawDrumModeButtons(status, panel: 1, into: c)
            Self.text("Volume", 24, 90, size: 14, weight: .medium, color: .secondary, into: c)
            Self.text(volume, 24, 128, size: 34, weight: .bold, into: c)
            Self.drawStatus(status, panel: 1, into: c)

        case let .clipView(view, beat, held, labels, active, status):
            if let repeatState = status?.noteRepeat {
                let buttons = Self.repeatButtons(repeatState, panel: 1)
                Self.drawButtons(buttons.0, active: buttons.1, into: c)
            } else {
                Self.drawButtons(labels, active: active, into: c)
            }
            if let view { Self.drawClip(view, beat: beat, held: held, into: c) }
            else { Self.drawTitle("Select a MIDI clip", into: c) }
            Self.drawStatus(status, panel: 1, into: c)
        case let .controls(page, panel, status):
            renderControls(page: page, panel: panel, status: status, into: c)

        case let .browser(page, detail, waveform, status):
            renderPlacesBrowser(page: page, detail: detail, waveform: waveform, status: status, into: c)

        case let .pigmentsBrowser(view, detail, waveform, status):
            renderPigmentsBrowser(view: view, detail: detail, waveform: waveform, status: status, into: c)

        case let .pigmentsEditor(view, panel, status):
            renderPigmentsEditor(view: view, panel: panel, status: status, into: c)

        case let .drums(layout, selectedOverride, status):
            Self.drawDrumModeButtons(status, panel: 0, into: c)
            let selected = Self.effectiveSelection(layout, override: selectedOverride)
            for (index, pad) in layout.pads.prefix(16).enumerated() {
                Self.drawDrumPad(index, pad, selected: index == selected, into: c)
            }

        case let .drumDetail(pad, editTrack, _, _, volume, recordTarget, status):
            Self.drawDrumModeButtons(status, panel: 1, into: c)
            Self.drawDrumHeader(pad, into: c)
            Self.fill(Self.box(12, 118, 456, 1), .high, into: c)
            for (i, kv) in [("Track", editTrack), ("Volume", volume)].enumerated() {
                let x = CGFloat(12 + i * 228)
                Self.text(kv.0, x, 148, size: 13, weight: .medium, color: .secondary, into: c)
                Self.text(kv.1, x, 174, size: 20, weight: .semibold, width: 216, into: c)
            }
            if !recordTarget.isEmpty {
                Self.fill(Self.box(12, 197, 8, 8), .rec, radius: 4, into: c)
                Self.text(recordTarget, 28, 205, size: 13, weight: .medium, color: .secondary, width: 440, into: c)
            }
            Self.drawStatus(status, panel: 1, into: c)

        case let .takeCue(title, value, recording, accentBeat):
            let accent: RGB = recording ? .rec : accentBeat ? .mute : .text
            Self.fill(Self.box(12, 16, 456, 240), .surface, radius: 12, into: c)
            Self.fill(Self.box(12, 16, 8, 240), accent, into: c)
            Self.text(title, 240, 83, size: 26, weight: .semibold, color: accent, width: 422, align: .center, into: c)
            Self.text(value, 240, 193, size: 80, weight: .bold, width: 430, align: .center, into: c)
        case let .patternHUD(hud, panel, status):
            Self.renderPatternHUD(hud, panel: panel, status: status, into: c)
        case let .marker(panel, frame):
            canvas.setFillColor(red: panel == 0 ? 0.4 : 0, green: 0.1, blue: panel == 1 ? 0.5 : 0, alpha: 1)
            canvas.fill(bounds)
            canvas.setFillColor(gray: 1, alpha: 1)
            canvas.fill(CGRect(x: (frame * (panel + 1) * 20) % 460, y: panel == 0 ? 41 : 173, width: 16, height: 37))
        }
        return full
    }

    /// Drum mode: D1–D4 run Undo, Redo, Capture and Quantize, and D8 offers Make playable when the
    /// selected track isn't receiving the pads. Note Repeat takes over both rows while on.
    private static func drawDrumModeButtons(_ status: StatusContext?, panel: Int, into c: CGContext) {
        if let r = status?.noteRepeat {
            let (labels, active) = repeatButtons(r, panel: panel)
            drawButtons(labels, active: active, into: c)
        } else if panel == 0 {
            drawButtons(drumButtons, active: [], into: c)
        } else {
            let scope = status?.knobScope ?? ""
            drawButtons([scope.isEmpty ? "" : "Knobs: " + scope, status?.drumClipAvailable == true ? "Clip" : "", "",
                         status?.canMakePlayable == true ? "Make playable" : ""], active: [], into: c)
        }
    }

    // MARK: - SHIFT legend

    /// What each button does on this page: the first half on the left display, the rest on the right.
    private static func drawLegend(_ lines: [LegendLine], panel: Int, into c: CGContext) {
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

    // MARK: - Control Pages

    /// Keep the four values under their own encoders while editing a selection or a curve.
    private static func studioPanel(_ page: ControlPage, panel: Int, accent: RGB, status: StatusContext?, into c: CGContext) {
        let rows = page.rows ?? []
        let first = 4 * panel
        fill(box(5, 64, 470, 112), .surface, radius: 6, into: c)
        drawStudioPlot(page, panel: panel, accent: accent, status: status, strip: nil, into: c)
        for col in 0..<4 where first+col < rows.count {
            let row = rows[first+col]
            let x = CGFloat(col * 120 + 60)
            let marker = row.automation == 1 ? "● " : row.automation == 2 ? "○ " : ""
            text(marker + row.label, x, 201, size: 13, weight: .medium, color: .secondary, width: 113, align: .center, into: c)
            text(row.value, x, 226, size: 16, weight: .semibold, color: .text, width: 113, align: .center, into: c)
        }
    }

    private static func drawStudioPlot(_ page: ControlPage, panel: Int, accent: RGB, status: StatusContext?,
                                       strip: StripClip?, into c: CGContext) {
        let rows = page.rows ?? []
        let picture = page.picture ?? []
        if strip != nil {
            fill(box(16, 66, 448, 108), .surface, into: c)
        }
        for i in 0...16 {
            let gx = 16 + 28 * Double(i)
            guard strip?.intersects(gx, gx + 1) ?? true else { continue }
            fill(box(gx, 72, 1, 96), i % 4 == 0 ? .ring : .high, into: c)
        }
        if page.workspace == "Events", picture.count >= 4 {
            for i in stride(from: 0, through: picture.count - 4, by: 4) {
                let start = 16 + 448 * (2 * picture[i] - Double(panel))
                let end = min(464, start + 896 * picture[i+1])
                let x = max(16, start)
                guard end > x else { continue }
                let width = max(2, end - x - 1)
                guard strip?.intersects(x, x + width) ?? true else { continue }
                let y = 159 - 85 * picture[i+2]
                fill(box(x, y, width, 8), picture[i+3] > 0 ? .text : accent, radius: 2, into: c)
            }
        } else if page.workspace == "Slices", !picture.isEmpty {
            if let peaks = page.samplePeaks {
                let half = peaks.count / 2
                let samples = panel == 0 ? peaks.prefix(half) : peaks.dropFirst(half)
                let expanded = samples.flatMap { [$0, $0] }
                drawWaveform(Waveform(peaks: expanded, seconds: 0), top: 64, height: 112, into: c)
            }
            for i in picture.indices.reversed() {
                let position = 2 * CGFloat(picture[i]) - CGFloat(panel)
                guard position >= 0, position <= 1 else { continue }
                fill(box(20 + position*440, 68, i == 0 ? 3 : 1, 104),
                     i == 0 ? .text : i < 3 ? .onLight : accent, into: c)
            }
        } else if page.workspace == "Automation", panel == 1, picture.count > 3 {
            let width = 448 / Double(picture.count-3)
            for (index, value) in picture.dropFirst(3).enumerated() {
                let x = 16 + Double(index) * width
                guard strip?.intersects(x, x + width) ?? true else { continue }
                fill(box(x, 160-84*value, width, 4), .text, into: c)
            }
        } else if page.workspace == "Automation", picture.count >= 3 {
            let count = Int(max(2, min(128, picture[2])))
            for i in 0..<count {
                let value = picture[0] + (picture[1]-picture[0]) * Double(i) / Double(count-1)
                let w = 448 / CGFloat(count)
                fill(box(16 + CGFloat(i)*w, 160-84*CGFloat(value), w, 4), accent, into: c)
            }
        } else if page.workspace == "Lock", let value = picture.first {
            fill(box(44, 117, 392, 6), .ring, radius: 3, into: c)
            fill(box(44, 117, 392 * CGFloat(value), 6), accent, radius: 3, into: c)
            fill(box(38 + 392 * CGFloat(value), 110, 12, 20), .text, radius: 4, into: c)
            text("A", 18, 126, size: 16, weight: .bold, color: .text, into: c)
            text("B", 449, 126, size: 16, weight: .bold, color: .text, into: c)
        } else {
            for i in 0..<min(8, rows.count) {
                guard let v = rows[i].norm else { continue }
                let height = 2 + 88 * CGFloat(max(0, min(1, v)))
                fill(box(22 + 56 * CGFloat(i), 166-height, 44, height), i/4 == panel ? accent : .ring, radius: 2, into: c)
            }
        }
        let playhead = hasStudioPlayhead(page, panel: panel) ? eventsPlayhead(page.eventsColumn, panel: panel) : 0..<0
        if !playhead.isEmpty {
            fill(box(Double(playhead.lowerBound), 66, Double(playhead.count), 108),
                 status?.recording == true ? .rec : .play, into: c)
        }
    }

    private func renderControls(page: ControlPage, panel: Int, status: StatusContext?, into c: CGContext) {
        let accent = RGB.live(status?.trackColor)
        Self.drawPageButtons(page, panel: panel, status: status, into: c)

        switch page.mode {
        case "Arrange":
            if let data = page.arrange {
                Self.drawArrangement(data, panel: panel, column: page.arrangementColumn,
                                     playheadLabel: page.arrangePlayheadLabel, status: status, strip: nil, into: c)
            }
        case "Device", "Channel":
            if panel == 0 {
                var detail = page.subtitle ?? ""
                if page.mode == "Device" && page.deviceLocked == true { detail = "Locked" }
                Self.drawTitle((page.inRack == true ? "In rack · " : "") + (page.title ?? page.mode), detail: detail, into: c)
            } else if page.mode == "Device", let footer = page.footer, !footer.isEmpty {
                // A warning about the device (an unconfigured plug-in) outranks the chain.
                Self.text(footer, 12, 52, size: 13, weight: .semibold, color: .mute, width: 456, into: c)
            } else if page.mode == "Device" {
                Self.drawChain(page, into: c)
            } else {
                Self.drawTitle(page.footer ?? "", into: c)
            }
            if page.picture != nil || page.workspace == "Effect" {
                Self.studioPanel(page, panel: panel, accent: accent, status: status, into: c)
                break
            }
            let rows = page.rows ?? []
            for col in 0..<4 {
                let index = panel * 4 + col
                Self.drawKnob(col: col, row: index < rows.count ? rows[index] : nil, accent: accent,
                              touched: status?.touchedKnobs.contains(index) == true, into: c)
            }

        case "Mixer":
            renderMixer(page: page, panel: panel, status: status, into: c)

        case "Step":
            if panel == 0 {
                Self.drawTitle(page.title ?? "Step", detail: page.subtitle ?? "", into: c)
                renderStepGrid(page: page, accent: accent, into: c)
            } else {
                Self.drawTitle(page.footer ?? "", into: c)
                let rows = page.rows ?? []
                for col in 0..<4 {
                    Self.drawKnob(col: col, row: col < rows.count ? rows[col] : nil, accent: accent,
                                  touched: status?.touchedKnobs.contains(col) == true, into: c)
                }
            }

        case "Session":
            renderSession(page: page, panel: panel, into: c)

        default: // Keys, Chords
            if panel == 0 { Self.drawTitle(page.title ?? page.mode, detail: page.subtitle ?? "", into: c) }
            else if let r = status?.noteRepeat, r.arp != nil, r.latched {
                // The arp's buttons have no room for Latch, so the right display names it.
                Self.drawTitle("", detail: "Arp latched", into: c)
            }
            renderNotePads(page: page, panel: panel, into: c)
        }
        if page.mode == "Arrange", panel == 0, let label = page.arrange?.targetLabel, var targetStatus = status {
            // The track list already shows the selected track: the left slot names the target clip.
            targetStatus.trackName = label
            Self.drawStatus(targetStatus, panel: panel, into: c)
        } else {
            // The Device page names its lock next to the device, so the status line needn't repeat it.
            Self.drawStatus(status, panel: panel, omit: page.mode == "Device" && page.deviceLocked == true ? ["Locked"] : [],
                            into: c)
        }
    }

    private static func drawChain(_ page: ControlPage, into c: CGContext) {
        let banks = page.banks?.count ?? 0
        let detail = banks > 8 ? "Page \((page.activeBank ?? 0) / 8 + 1) of \((banks + 7) / 8)" : ""
        let limit: CGFloat = detail.isEmpty ? 468 : 330
        var x: CGFloat = 12
        let chain = page.deviceChain ?? []
        // A lone device is already the left display's title; the chain only earns its line with neighbours to show.
        if chain.count <= 1 { drawTitle("", detail: detail, into: c); return }
        for (i, name) in chain.enumerated() {
            let active = i == page.activeDevice
            guard x < limit - 20 else { break }
            x += text(name, x, 52, size: 13, weight: active ? .semibold : .medium,
                      color: active ? .text : .tertiary, width: limit - x, into: c)
            if i < chain.count - 1 {
                x += 6
                x += text("›", x, 52, size: 13, weight: .medium, color: .tertiary, into: c) + 6
            }
        }
        text(detail, 468, 52, size: 13, weight: .medium, color: .secondary, width: 130, align: .right, into: c)
    }

    private func renderMixer(page: ControlPage, panel: Int, status: StatusContext?, into c: CGContext) {
        let rows = page.rows ?? []
        for col in 0..<4 {
            let index = panel * 4 + col
            let x = CGFloat(col * 120 + 4)
            guard index < rows.count else { continue }
            let row = rows[index]
            let touched = status?.touchedKnobs.contains(index) == true
            Self.fill(Self.box(x, 34, 112, 206), Self.mixerCardColor(row, touched: touched), radius: 8, into: c)
            let chip = RGB.live(row.color)
            Self.fill(Self.box(x + 6, 40, 100, 22), chip, radius: 5, into: c)
            Self.text((row.automation == 1 ? "● " : row.automation == 2 ? "○ " : "") + row.label, x + 56, 56, size: 13, weight: .semibold, color: chip.foreground, width: 88, align: .center, into: c)

            Self.drawMeter(row.meter, col: col, into: c)
            let norm = max(0, min(1, CGFloat(row.norm ?? 0)))
            let rail = Self.box(x + 60, 74, 4, 120)
            if row.bipolar == true {
                let bar = Self.box(x + 40, 130, 44, 4)
                Self.fill(bar, .rail, radius: 2, into: c)
                let mid = bar.midX, target = bar.minX + norm * bar.width
                Self.fill(CGRect(x: min(mid, target), y: bar.minY, width: max(2, abs(target - mid)), height: 4), .secondary, radius: 2, into: c)
                Self.fill(CGRect(x: target - 3, y: bar.midY - 7, width: 6, height: 14), .text, radius: 2, into: c)
            } else {
                Self.fill(rail, .rail, radius: 2, into: c)
                Self.fill(CGRect(x: rail.minX, y: rail.minY, width: 4, height: max(2, rail.height * norm)), .secondary, radius: 2, into: c)
                let thumbY = rail.minY + rail.height * norm - 4
                Self.fill(CGRect(x: rail.midX - 14, y: thumbY, width: 28, height: 8), .text, radius: 3, into: c)
            }
            Self.text(row.value, x + 56, 212, size: touched ? 17 : 15, weight: .semibold, width: 104, align: .center, into: c)
            let flags: [(String, Bool, RGB)] = [("M", row.mute == true, .mute), ("S", row.solo == true, .solo), ("R", row.arm == true, .rec)]
            for (i, flag) in flags.enumerated() {
                let fx = x + 20 + CGFloat(i) * 26
                if flag.1 { Self.fill(Self.box(fx - 2, 220, 22, 16), flag.2, radius: 4, into: c) }
                Self.text(flag.0, fx + 9, 232, size: 11.5, weight: .semibold, color: flag.1 ? .dark : .tertiary, align: .center, into: c)
            }
        }
    }

    private static func stepCellRect(_ index: Int) -> CGRect {
        box(CGFloat((index % 4) * 120 + 4), CGFloat(64 + (index / 4) * 45), 112, 40)
    }

    private static func drawStepCell(_ index: Int, pads: [String], lights: [String], velocities: [Int],
                                     stepPlayhead: Int?, accent: RGB, into c: CGContext) {
        let x = CGFloat((index % 4) * 120 + 4), top = CGFloat(64 + (index / 4) * 45)
        let r = Self.box(x, top, 112, 40)
        let state = index < lights.count ? lights[index] : "empty"
        let velocity = index < velocities.count ? velocities[index] : 0
        let selected = state == "root"
        let on = velocity > 0
        let fillColor: RGB = selected ? .text : state == "off" ? .bg : on ? .high : .surface
        Self.fill(r, fillColor, radius: 6, into: c)
        if stepPlayhead == index || state == "playhead" {
            Self.stroke(r, .play, radius: 6, width: 2, into: c)
        }
        if on {
            let width = max(6, 92 * CGFloat(velocity) / 127)
            Self.fill(Self.box(x + 10, top + 28, width, 4), selected ? .bg : accent, radius: 2, into: c)
            Self.text("\(velocity)", x + 10, top + 20, size: 13, weight: .semibold, color: selected ? .bg : .text, into: c)
        }
        let label = pads[index]
        if !label.isEmpty && label != "●" {
            Self.text(label, x + 102, top + 20, size: 11.5, weight: .medium,
                      color: selected ? .onLight : .tertiary, width: 60, align: .right, into: c)
        }
    }

    private func renderStepGrid(page: ControlPage, accent: RGB, into c: CGContext) {
        guard let pads = page.pads, pads.count == 16 else {
            Self.text(page.footer ?? "Select a looping MIDI clip", 240, 150, size: 17, weight: .medium,
                      color: .secondary, width: 440, align: .center, into: c)
            return
        }
        let lights = page.lights ?? []
        let velocities = page.velocities ?? []
        for index in 0..<16 {
            Self.drawStepCell(index, pads: pads, lights: lights, velocities: velocities,
                              stepPlayhead: page.stepPlayhead, accent: accent, into: c)
        }
    }

    private func renderSession(page: ControlPage, panel: Int, into c: CGContext) {
        let pads = page.pads ?? []
        let lights = page.lights ?? []
        let colors = page.padColors ?? []
        let columns = page.columns ?? []
        let columnColors = page.columnColors ?? []
        for col in 0..<2 {
            let column = panel * 2 + col
            let x = CGFloat(col * 240 + 4)
            if column < columns.count {
                let tc = RGB.live(columnColors.indices.contains(column) ? columnColors[column] : 0)
                Self.fill(Self.box(x + 2, 40, 10, 10), tc, radius: 2, into: c)
                Self.text(columns[column], x + 18, 50, size: 14, weight: .semibold, width: 210, into: c)
            }
            guard pads.count == 16 else { continue }
            for row in 0..<4 {
                let index = row * 4 + column
                let top = CGFloat(60 + row * 46)
                let r = Self.box(x, top, 232, 42)
                let state = index < lights.count ? lights[index] : "empty"
                if state == "empty" || state == "off" {
                    Self.fill(r, .surface, radius: 6, into: c)
                    continue
                }
                let clip = RGB.live(index < colors.count ? colors[index] : 0)
                let solid = state == "playing" || state == "record"
                let fillColor = solid ? clip : clip.mixed(into: .bg, 0.38)
                Self.fill(r, fillColor, radius: 6, into: c)
                let fg = solid ? clip.foreground : .text
                let glyph = ["playing": "▶", "record": "●", "queued": "▷"][state] ?? ""
                var textX = x + 14
                if !glyph.isEmpty {
                    let glyphColor: RGB = state == "record" ? (clip.luminance > 0.55 ? RGB(0xB00000) : .text) : fg
                    Self.text(glyph, x + 14, top + 27, size: 13, weight: .semibold, color: glyphColor, into: c)
                    textX = x + 34
                }
                let trailing = state == "queued" ? "Next" : ""
                let trailingWidth = trailing.isEmpty ? 0 : Self.text(trailing, x + 220, top + 27, size: 12, weight: .medium,
                                                                     color: .secondary, align: .right, into: c) + 10
                Self.text(pads[index], textX, top + 27, size: 16, weight: .semibold, color: fg,
                          width: x + 220 - textX - trailingWidth, into: c)
            }
        }
    }

    private func renderNotePads(page: ControlPage, panel: Int, into c: CGContext) {
        guard panel == 0, let pads = page.pads, pads.count == 16 else { return }
        let lights = page.lights ?? []
        for index in pads.indices {
            let col = index % 4, row = index / 4
            let x = CGFloat(col * 120 + 4), top = CGFloat(62 + row * 46)
            let state = lights.indices.contains(index) ? lights[index] : ""
            let root = state == "root"
            Self.fill(Self.box(x, top, 112, 42), root ? .high : .surface, radius: 5, into: c)
            let off = state == "off" || state == "empty"
            Self.text(pads[index], x + 56, top + 26, size: 15, weight: root ? .bold : .medium,
                      color: off ? .tertiary : root ? .text : .secondary,
                      width: 104, align: .center, into: c)
        }
    }

    // MARK: - Live Places Browser

    private static func drawList(_ rows: [(String, String, Bool)], into c: CGContext) {
        for (i, row) in rows.prefix(8).enumerated() {
            let top = CGFloat(62 + i * 22)
            if row.2 { fill(box(4, top, 472, 21), .high, radius: 5, into: c) }
            let trailing = row.1.isEmpty ? 0 : text(row.1, 462, top + 15, size: 13, weight: .medium,
                                                    color: .tertiary, width: 120, align: .right, into: c) + 12
            text(row.0, 14, top + 15, size: 15, weight: row.2 ? .semibold : .medium,
                 color: row.2 ? .text : .secondary, width: 448 - trailing, into: c)
        }
    }

    private static func drawWaveform(_ waveform: Waveform, top: CGFloat, height: CGFloat, into c: CGContext) {
        let mid = H - (top + height / 2)
        c.setFillColor(red: RGB.secondary.r, green: RGB.secondary.g, blue: RGB.secondary.b, alpha: 1)
        for (i, peak) in waveform.peaks.prefix(96).enumerated() {
            let h = max(2, CGFloat(min(1, peak)) * (height - 16))
            c.fill(CGRect(x: 20 + CGFloat(i) * 4.6, y: mid - h / 2, width: 2.6, height: h))
        }
    }

    private func renderPlacesBrowser(page: ControlPage, detail: Bool, waveform: Waveform?, status: StatusContext?, into c: CGContext) {
        let labels = Array((page.softLabels ?? []).dropFirst(detail ? 4 : 0).prefix(4))
        let active = Set((page.softActive ?? []).filter { $0 / 4 == (detail ? 1 : 0) }.map { $0 % 4 })
        Self.drawButtons(labels, active: active, into: c)
        if detail {
            Self.drawTitle(page.title ?? "", detail: waveform.map { String(format: "%.2f s", $0.seconds) } ?? "", into: c)
            Self.fill(Self.box(4, 64, 472, 120), .surface, radius: 8, into: c)
            if let waveform {
                Self.drawWaveform(waveform, top: 64, height: 120, into: c)
            } else {
                let note = page.localFile != nil ? "Reading audio…" : (page.preview ?? "")
                Self.text(note, 240, 130, size: 14, weight: .medium, color: .tertiary, width: 440, align: .center, into: c)
            }
            Self.text(page.footer ?? "", 12, 210, size: 13, weight: .medium, color: .secondary, into: c)
            if waveform != nil || page.localFile == nil, let preview = page.preview, !preview.isEmpty {
                Self.text(preview, 12, 232, size: 13, weight: .medium, color: .tertiary, into: c)
            }
        } else {
            Self.drawTitle(page.location ?? "Browser", detail: page.subtitle ?? "", into: c)
            Self.drawList((page.rows ?? []).map { ($0.label, $0.value == "Folder" ? "›" : "", $0.selected == true) }, into: c)
        }
        Self.drawStatus(status, panel: detail ? 1 : 0, into: c)
    }

    // MARK: - Pigments NKS Browser

    private func renderPigmentsBrowser(view: PigmentsBrowserView, detail: Bool, waveform: Waveform?, status: StatusContext?, into c: CGContext) {
        if !detail {
            Self.drawButtons(["Places", view.typeFilter, view.charFilter, view.bankFilter], active: [], into: c)
            let count = view.totalCount > 0
                ? "\((view.selectedIndex + 1).formatted()) of \(view.totalCount.formatted())" : ""
            let title = (status?.trackName.isEmpty == false) ? "Pigments → \(status!.trackName)" : "Pigments"
            Self.drawTitle(title, detail: count, into: c)
            if view.rows.isEmpty {
                Self.text(view.presetName, 240, 150, size: 15, weight: .medium, color: .secondary, align: .center, into: c)
            }
            Self.drawList(view.rows.map { ($0.name, $0.subtitle, $0.selected) }, into: c)
            Self.drawStatus(status, panel: 0, into: c)
            return
        }
        Self.drawButtons(["Preview", "Auto-preview", "Stop", view.canLoad ? "Load" : ""],
                         active: view.autoPreview ? [1] : [], into: c)
        Self.text(view.presetName, 12, 60, size: 24, weight: .bold, into: c)
        let tags = (view.types + view.characters).joined(separator: ", ")
        let byline = [view.author, view.bank, tags].filter { !$0.isEmpty }.joined(separator: "  ·  ")
        Self.text(byline, 12, 82, size: 13, weight: .medium, color: .secondary, into: c)
        if let waveform {
            Self.fill(Self.box(4, 94, 472, 76), .surface, radius: 8, into: c)
            Self.drawWaveform(waveform, top: 94, height: 76, into: c)
        } else if !view.comment.isEmpty {
            for (i, line) in Self.wrap(view.comment, width: 456, size: 14, weight: .medium).prefix(3).enumerated() {
                Self.text(line, 12, 116 + CGFloat(i) * 20, size: 14, weight: .medium, color: .secondary, width: 456, into: c)
            }
        }
        if !view.macroNames.isEmpty {
            Self.text("Macros", 12, 188, size: 13, weight: .medium, color: .secondary, into: c)
            for (i, name) in view.macroNames.prefix(4).enumerated() {
                Self.text(name, CGFloat(12 + i * 117), 208, size: 14, weight: .semibold, width: 110, into: c)
            }
        }
        Self.text(view.status, 12, 238, size: 13, weight: .medium, color: .tertiary, into: c)
        Self.drawStatus(status, panel: 1, into: c)
    }
}

extension PanelFace {
    /// One or two horizontal clip bands for strip-only playhead redraws (avoiding bounding-box expansion on loop wraps).
    private struct StripClip {
        let first: ClosedRange<Double>
        let second: ClosedRange<Double>?

        init(_ strips: [CGRect]) {
            let pad = 1.0
            first = (Double(strips[0].minX) - pad)...(Double(strips[0].maxX) + pad)
            second = strips.count > 1 ? (Double(strips[1].minX) - pad)...(Double(strips[1].maxX) + pad) : nil
        }

        @inline(__always)
        func intersects(_ x0: Double, _ x1: Double) -> Bool {
            if x0 <= first.upperBound && x1 >= first.lowerBound { return true }
            if let second, x0 <= second.upperBound && x1 >= second.lowerBound { return true }
            return false
        }
    }

    private static func hasStudioPlayhead(_ page: ControlPage, panel: Int) -> Bool {
        if page.workspace == "Events" { return page.picture != nil }
        if page.workspace == "Automation" { return panel == 1 && (page.picture?.count ?? 0) > 3 }
        return false
    }

    private static func patternHUDStatusEqual(_ a: StatusContext?, _ b: StatusContext?, panel: Int) -> Bool {
        guard statusEqualForPanel(a, b, panel: panel) else { return false }
        if panel == 0 {
            return a?.playing == b?.playing && a?.recording == b?.recording
        }
        return true
    }

    private static func drawClip(_ view: ClipViewData, beat: Double?, held: [UInt8],
                                 strip: StripClip? = nil, into c: CGContext) {
        let length = view.loopEnd - view.loopStart
        guard length > 0, view.bar > 0 else { return }
        let accent = RGB.live(view.color)
        let recording = view.showsRecording
        let bars = max(1, ceil(length/view.bar))
        if strip == nil {
            text(view.name, 6, 48, size: 15, weight: .semibold, width: 316, into: c)
            text((recording ? "● REC · " : "") + String(format: "%.0f bars", bars), 474, 48,
                 color: recording ? .rec : .secondary, width: 148, align: .right, into: c)
        }
        if view.audio {
            drawAudioClip(view, beat: beat, accent: accent, strip: strip, into: c)
            return
        }

        let heldNotes = recording ? held.map(Int.init) : []
        let drumPitches: [Int]
        let melodicLow: Int
        let melodicHigh: Int
        let pitchCount: Int
        if view.isDrum {
            drumPitches = Set(view.lanes.map(\.pitch) + heldNotes).sorted(by: >)
            melodicLow = 0; melodicHigh = -1
            pitchCount = drumPitches.count
        } else {
            let low = max(0, min(127, min(view.minPitch, heldNotes.min() ?? 127)))
            let high = max(low, min(127, max(view.maxPitch, heldNotes.max() ?? 0)))
            drumPitches = []
            melodicLow = low; melodicHigh = high
            pitchCount = high - low + 1
        }
        let height = 174.0 / Double(max(1, pitchCount))
        if strip != nil {
            fill(box(54, 54, 422, 188), .bg, into: c)
        }
        let rowX = strip == nil ? 4.0 : 54.0
        let rowW = strip == nil ? 470.0 : 420.0
        for i in 0..<pitchCount {
            let pitch = view.isDrum ? drumPitches[i] : (melodicHigh - i)
            let y = 68 + Double(i)*height
            fill(box(rowX, y, rowW, height), i.isMultiple(of: 2) ? .surface : .bg, into: c)
            if strip == nil {
                if view.isDrum {
                    let lane = view.lanes.first { $0.pitch == pitch }
                    fill(box(5, y, 3, height), .live(lane?.color ?? view.color), into: c)
                    let size = min(11, height - 1)
                    text(lane?.name ?? "\(pitch)", 10, y + height / 2 + size * 0.35, size: size, width: 41, into: c)
                } else if pitch.isMultiple(of: 12) {
                    fill(box(54, y+height-1, 420, 1), .high, into: c)
                    text(noteName(UInt8(pitch)), 7, y+height, size: 10, color: .secondary, width: 43, into: c)
                }
            } else if !view.isDrum && pitch.isMultiple(of: 12) {
                fill(box(54, y+height-1, 420, 1), .high, into: c)
            }
        }
        fill(box(54, 54, 420, 14), .surface, into: c)
        let barStride = max(1, ceil(bars/16))
        for bar in stride(from: 0.0, to: bars, by: barStride) {
            let x = 54 + bar*view.bar/length*420
            if strip?.intersects(x, x + 1) ?? true {
                fill(box(x, 54, 1, 188), .high, into: c)
            }
            if strip?.intersects(x + 2, x + 25) ?? true {
                text(String(format: "%.0f", bar+1), x+2, 65, size: 9, color: .secondary, width: 23, into: c)
            }
        }
        if length <= 96 {
            for beat in stride(from: 1.0, to: length, by: 1) where beat.truncatingRemainder(dividingBy: view.bar) != 0 {
                let bx = 54 + beat/length*420
                guard strip?.intersects(bx, bx + 1) ?? true else { continue }
                fill(box(bx, 68, 1, 174), .raised, into: c)
            }
        }
        c.saveGState()
        c.clip(to: box(54, 68, 420, 174))
        let hasLanes = !view.lanes.isEmpty
        for n in view.notes where n.count == 5 && n[0] >= 0 && n[0] < 128 {
            let x = 54+max(0, n[1])/length*420
            let w = min(474-x, max(3, n[2]/length*420))
            guard w > 0, strip?.intersects(x, x + w) ?? true else { continue }
            let pitch = Int(n[0])
            let row: Int
            if !view.isDrum {
                guard pitch >= melodicLow && pitch <= melodicHigh else { continue }
                row = melodicHigh - pitch
            } else {
                guard let found = drumPitches.firstIndex(of: pitch) else { continue }
                row = found
            }
            let rect = box(x, 69+Double(row)*height, w, max(1, height-2))
            let lane = hasLanes ? view.lanes.first { $0.pitch == pitch } : nil
            let color = (lane.map { RGB.live($0.color) } ?? accent).mixed(into: .bg, 0.45+0.55*n[3]/127)
            if n[4] == 0 { fill(rect, color, radius: 2, into: c) }
            else { stroke(rect, color, radius: 2, width: 1, into: c) }
        }
        c.restoreGState()
        if let column = view.column(at: beat) {
            let x = Double(column)
            fill(box(x, 54, 2, 188), recording ? .rec : view.playing ? .play : .secondary, into: c)
            for pitch in heldNotes {
                let row: Int? = view.isDrum ? drumPitches.firstIndex(of: pitch) : (pitch >= melodicLow && pitch <= melodicHigh ? melodicHigh - pitch : nil)
                if let row {
                    let top = 69 + Double(row) * height
                    fill(box(x, top, min(6, 476 - x), min(242 - top, max(1, height - 2))), .text, radius: 1, into: c)
                }
            }
        }
    }

    private static func drawAudioClip(_ view: ClipViewData, beat: Double?, accent: RGB,
                                      strip: StripClip? = nil, into c: CGContext) {
        let area = box(16, 62, 448, 128)
        if strip != nil { fill(area, .bg, into: c) }
        fill(area, .surface, radius: 8, into: c)
        if let waveform = view.waveform, !waveform.peaks.isEmpty {
            let mid = H - (62 + 64)
            let waveColor = accent.mixed(into: .text, 0.35)
            c.setFillColor(red: waveColor.r, green: waveColor.g, blue: waveColor.b, alpha: 1)
            let step = 440.0 / Double(waveform.peaks.count)
            let width = max(1.5, step - 1.5)
            for (i, peak) in waveform.peaks.enumerated() {
                let x = 20 + Double(i) * step
                guard strip?.intersects(x, x + width) ?? true else { continue }
                let h = max(2, CGFloat(min(1, peak)) * 108)
                c.fill(CGRect(x: x, y: mid - h / 2, width: width, height: h))
            }
        } else {
            text("Audio clip", 240, 130, size: 14, weight: .medium, color: .tertiary, width: 420, align: .center, into: c)
        }
        if let column = view.column(at: beat) {
            fill(box(Double(column), 62, 2, 128), view.showsRecording ? .rec : view.playing ? .play : .secondary, into: c)
        }
        guard strip == nil else { return }
        var badges = [(String, RGB)]()
        if view.muted == true { badges.append(("Muted", .mute)) }
        if view.warping == true { badges.append(("Warp", .play)) }
        if view.looping == true { badges.append(("Loop", .text)) }
        if let gain = view.gainText, !gain.isEmpty { badges.append((gain, .secondary)) }
        if let pitch = view.pitchCoarse, pitch != 0 {
            badges.append((pitch > 0 ? "+\(pitch) st" : "\(pitch) st", .secondary))
        }
        var bx: CGFloat = 16
        for (label, color) in badges {
            let w = measure(label, size: 12, weight: .semibold) + 14
            guard bx + w <= 464 else { break }
            fill(box(bx, 206, w, 22), .raised, radius: 5, into: c)
            text(label, bx + w / 2, 221, size: 12, weight: .semibold, color: color, width: w - 6, align: .center, into: c)
            bx += w + 8
        }
    }

    /// Events draws the clip across both displays (448 columns each, starting 16 in);
    /// Automation's Session envelope occupies panel 1's 448 columns (448..<896).
    private static func eventsPlayhead(_ column: Int?, panel: Int) -> Range<Int> {
        guard let column else { return 0..<0 }
        let start = 16 + column - 448 * panel
        return start >= 16 && start < 464 ? start..<min(464, start + 2) : 0..<0
    }

    private static func arrangementPlayhead(_ column: Int?, panel: Int, wide: Bool) -> Range<Int> {
        guard let column else { return 0..<0 }
        let local = column - panel * 480
        let start = max(panel == 0 ? 84 : 0, local)
        let rightLimit = wide && panel == 0 ? 480 : 476
        let end = min(rightLimit, local + 2)
        return start < end ? start..<end : 0..<0
    }

    private static func drawArrangement(_ data: ArrangeData, panel: Int, column: Int?,
                                        playheadLabel: String?, status: StatusContext?,
                                        strip: StripClip?, into c: CGContext) {
        guard panel == 0 || data.wide else { return }
        let origin = Double(panel*480)
        let left = panel == 0 ? 84.0 : 0.0
        let right = data.wide && panel == 0 ? 480.0 : 476.0
        let rows = data.rowCount
        let height = 192.0 / Double(rows)   // 48, 32 or 24 px
        let compact = rows > 4
        guard (1...32).contains(data.viewBars), data.bar > 0 else { return }
        let count = data.viewBars * (data.wide ? 2 : 1)
        func x(_ beat: Double) -> Double { data.x(beat) - origin }
        if strip != nil {
            fill(box(left, 32, right - left, 212), .bg, into: c)
        }
        for (i, track) in data.tracks.prefix(rows).enumerated() {
            let top = 52+Double(i)*height
            fill(box(left, top, right-left, height-2), i.isMultiple(of: 2) ? .surface : .raised, into: c)
            if strip == nil && panel == 0 {
                fill(box(4, top, 78, height-2), track.selected ? .high : .surface, radius: 4, into: c)
                let trackColor = RGB.live(track.color)
                fill(box(4, top, 4, height-2), trackColor, into: c)
                let hasGroup = track.group?.isEmpty == false
                let nameWidth: CGFloat = hasGroup ? (rows == 8 ? 44 : 48) : (rows == 8 ? 56 : 68)
                text(track.name, 11, top + (rows == 8 ? 13 : 16), size: rows == 8 ? 9.5 : compact ? 10.5 : 12, width: nameWidth, into: c)
                if let group = track.group, !group.isEmpty {
                    let pillW: CGFloat = 14, pillH: CGFloat = rows == 8 ? 12 : 14
                    let pillTop = top + (rows == 8 ? 3 : 4)
                    fill(box(64, pillTop, pillW, pillH), trackColor, radius: 3, into: c)
                    text(group, 64 + pillW / 2, pillTop + (rows == 8 ? 10 : 11), size: rows == 8 ? 9 : 10,
                         weight: .bold, color: trackColor.foreground, width: 12, align: .center, into: c)
                }
                var badgeX = 12.0
                for (active, label, color) in [(track.mute, "M", RGB.mute), (track.solo, "S", .solo), (track.arm, "R", .rec)] where active {
                    if rows == 8 { fill(box(56 + badgeX, top+9, 4, 4), color, radius: 2, into: c) }
                    else if compact { fill(box(badgeX, top+21, 5, 5), color, radius: 2, into: c) }
                    else { text(label, badgeX, top+35, size: 11, color: color, into: c) }
                    badgeX += rows == 8 ? 5 : 14
                }
            }
        }
        // Cue names and bar numbers share the ruler: a cue's name wins, and bar numbers under it are skipped.
        var cueSpans = [ClosedRange<Double>]()
        for cue in data.cues ?? [] {
            let pos = x(cue.time)
            guard pos >= left && pos < right - 2 else { continue }
            guard strip?.intersects(pos - 2, pos + 96) ?? true else { continue }
            let drawCue = strip?.intersects(pos - 2, pos + 64) ?? true
            if drawCue { fill(box(pos, 38, 2, 14), .mute, into: c) }
            if !cue.name.isEmpty, pos + 4 < right - 20 {
                let maxW = min(56, right - pos - 6)
                let w = drawCue
                    ? text(cue.name, pos + 4, 49, size: 9.5, weight: .semibold, color: .mute, width: maxW, into: c)
                    : min(maxW, measure(cue.name, size: 9.5, weight: .semibold))
                cueSpans.append((pos - 2)...(pos + 4 + w + 3))
            } else {
                cueSpans.append((pos - 2)...(pos + 3))
            }
        }
        let barLabelStep = max(1, data.viewBars/8)
        for n in 0..<count {
            let beat = data.viewStart + Double(n)*data.bar
            let pos = x(beat)
            guard pos >= left && pos < right else { continue }
            if strip?.intersects(pos, pos + 1) ?? true {
                fill(box(pos, 39, 1, 205), .high, into: c)
            }
            if n.isMultiple(of: barLabelStep), strip?.intersects(pos + 2, pos + 32) ?? true {
                let label = String(format: "%.0f", floor(beat/data.bar)+1)
                let span = (pos + 2)...(pos + 2 + measure(label, size: 10, weight: .semibold))
                if !cueSpans.contains(where: { $0.overlaps(span) }) {
                    text(label, pos+2, 49, size: 10, width: 30, into: c)
                }
            }
        }
        c.saveGState()
        c.clip(to: box(left, 52, right - left, 192))
        for (i, track) in data.tracks.prefix(rows).enumerated() {
            let top = 54+Double(i)*height
            let clipHeight = height - (rows == 8 ? 4 : 6)
            for clip in track.clips {
                let clipStart = x(clip.start), clipEnd = x(clip.end)
                let start = max(left, clipStart), end = min(right, clipEnd)
                guard end > start else { continue }
                let drawLeft = max(left - 4, clipStart)
                let drawRight = end + min(4, clipEnd - end)
                guard strip?.intersects(drawLeft, drawRight) ?? true else { continue }
                let color = RGB.live(clip.color).mixed(into: .bg, clip.muted ? 0.21 : track.mute ? 0.42 : 1)
                fill(box(drawLeft, top, drawRight - drawLeft, clipHeight),
                     color, radius: rows == 8 ? 3 : 4, into: c)
                if clip.loopLen > 0.05 {
                    var seam = clip.start + clip.loopLen
                    while seam < clip.end - 0.01 {
                        let sx = x(seam)
                        if sx > start + 2 && sx < end - 2 && (strip?.intersects(sx, sx + 1) ?? true) {
                            fill(box(sx, top + 2, 1, max(2, clipHeight - 4)), .bg, into: c)
                        }
                        seam += clip.loopLen
                    }
                }
                if clip.muted || clip.targeted, end - start > 3 {
                    stroke(box(start+1, top+1, end-start-2, height - (rows == 8 ? 6 : 8)),
                           clip.targeted ? .text : .tertiary, radius: 3, width: clip.targeted ? 2 : 1, into: c)
                }
                if end-start >= 26, panel == 0 || clipStart >= left, strip?.intersects(start + 4, end - 4) ?? true {
                    let prefix = clip.muted && end - start >= 68 ? "Off · " : ""
                    text(prefix + clip.name, start+4, top+height/2, size: rows == 8 ? 9.5 : 11, color: color.foreground, width: end-start-8, into: c)
                }
            }
        }
        c.restoreGState()
        let start = x(data.loopStart), end = x(data.loopStart+data.loopLength)
        let loopL = max(left, start), loopR = min(right, end)
        if loopR > loopL && (strip?.intersects(loopL, loopR) ?? true) {
            fill(box(loopL, 32, loopR - loopL, 6), data.loopOn ? .text : .tertiary, into: c)
        }
        for edge in [start, end] where edge >= left && edge < right && (strip?.intersects(edge, edge + 1) ?? true) {
            fill(box(edge, 38, 1, 206), .tertiary, into: c)
        }
        let playhead = arrangementPlayhead(column, panel: panel, wide: data.wide)
        if !playhead.isEmpty {
            fill(box(Double(playhead.lowerBound), 32, Double(playhead.count), 212),
                 data.recording ? .rec : data.playing ? .play : .text, into: c)
        }
        guard strip == nil else { return }
        if status?.arrangeHudActive == true, let knobs = data.knobs, !knobs.isEmpty {
            let touched = status?.touchedKnobs ?? []
            let startIdx = panel == 1 ? 4 : (!data.wide && touched.contains(where: { $0 >= 4 }) ? 4 : 0)
            fill(box(0, 214, 480, 32), .bg, into: c)
            let accent = RGB.live(status?.trackColor)
            for col in 0..<4 {
                let idx = startIdx + col
                let cx = CGFloat(col * 120 + 4)
                let card = box(cx, 216, 112, 28)
                let isTouched = touched.contains(idx)
                fill(card, isTouched ? .high : .surface, radius: 5, into: c)
                if isTouched { stroke(card, accent, radius: 5, width: 1.5, into: c) }
                if idx < knobs.count, !knobs[idx].label.isEmpty {
                    let value = idx == 3 ? (playheadLabel ?? knobs[idx].value) : knobs[idx].value
                    text(knobs[idx].label, cx + 56, 227, size: 9.5, weight: .medium,
                         color: isTouched ? .text : .secondary, width: 102, align: .center, into: c)
                    text(value, cx + 56, 240, size: 11, weight: .semibold,
                         color: isTouched ? accent : .text, width: 102, align: .center, into: c)
                }
            }
        }
    }

    private static let patternPlayheadCardRect = box(364, 66, 112, 114)

    private static func drawPatternHUDCard(col: Int, title: String, value: String, color: RGB,
                                           accent: RGB, touched: Bool, into c: CGContext) {
        let cx = CGFloat(col * 120 + 4)
        let rect = box(cx, 66, 112, 114)
        if touched {
            fill(rect, .high, radius: 8, into: c)
            stroke(rect, accent, radius: 8, width: 1.5, into: c)
        }
        text(title, cx + 56, 94, size: 13, weight: .medium, color: touched ? .text : .secondary, width: 100, align: .center, into: c)
        text(value, cx + 56, 150, size: 22, weight: .bold, color: color, width: 100, align: .center, into: c)
    }

    private static func drawPatternRuler(_ hud: PatternHUD, accent: RGB, status: StatusContext?,
                                         strip: StripClip?, into c: CGContext) {
        if strip != nil {
            fill(box(20, 82, 442, 100), .surface, into: c)
        }
        let barLen = max(1.0, hud.bar)
        let (viewStart, viewSpan) = hud.ruler
        let spanBars = viewSpan / barLen
        func rx(_ beat: Double) -> CGFloat { hud.rulerX(beat) }
        // Cue names win the ruler; a bar number that would run into one is skipped.
        var cueSpans = [ClosedRange<CGFloat>]()
        for cue in hud.cues {
            let cx = rx(cue.time)
            guard cx >= 20 && cx <= 458 else { continue }
            guard strip?.intersects(Double(cx) - 2, Double(cx) + 96) ?? true else { continue }
            let w = cue.name.isEmpty ? 0 : min(52, measure(cue.name, size: 9, weight: .semibold))
            cueSpans.append((cx - 2)...(cx + 4 + w + 3))
        }
        let strideBars = max(1, Int(spanBars / 8))
        for n in stride(from: 0, through: Int(spanBars), by: strideBars) {
            let beat = viewStart + Double(n) * barLen
            let px = rx(beat)
            if strip?.intersects(Double(px), Double(px) + 1) ?? true {
                fill(box(px, 86, 1, 92), .high, into: c)
            }
            if strip?.intersects(Double(px) + 3, Double(px) + 35) ?? true {
                let label = String(Int(floor(beat / barLen)) + 1)
                let span = (px + 3)...(px + 3 + measure(label, size: 10, weight: .semibold))
                if !cueSpans.contains(where: { $0.overlaps(span) }) {
                    text(label, px + 3, 98, size: 10, color: .secondary, width: 32, into: c)
                }
            }
        }
        if hud.punchIn {
            let preStart = max(viewStart, hud.loopStart - barLen)
            let preX = rx(preStart), preEnd = rx(hud.loopStart)
            if preEnd > preX && (strip?.intersects(Double(preX), Double(preEnd)) ?? true) {
                fill(box(preX, 114, preEnd - preX, 34), RGB.solo.mixed(into: .bg, 0.35), radius: 3, into: c)
            }
        }
        let ls = max(20, min(460, rx(hud.loopStart)))
        let le = max(20, min(460, rx(hud.loopStart + hud.loopLength)))
        if le > ls && (strip?.intersects(Double(ls), Double(le)) ?? true) {
            fill(box(ls, 112, le - ls, 38), (hud.looping ? accent : .tertiary).mixed(into: .bg, 0.65), radius: 5, into: c)
            fill(box(ls, 106, le - ls, 5), hud.looping ? .text : .tertiary, radius: 2, into: c)
        }
        for cue in hud.cues {
            let cx = rx(cue.time)
            guard cx >= 20 && cx <= 458 else { continue }
            guard strip?.intersects(Double(cx), Double(cx) + 56) ?? true else { continue }
            fill(box(cx, 82, 2, 16), .mute, into: c)
            if !cue.name.isEmpty {
                text(cue.name, cx + 4, 92, size: 9, weight: .semibold, color: .mute, width: 52, into: c)
            }
        }
        if let column = hud.playheadColumn {
            fill(box(Double(column), 82, 2, 100), status?.recording == true ? .rec : status?.playing == true ? .play : .text, into: c)
        }
    }

    private static func renderPatternHUD(_ hud: PatternHUD, panel: Int, status: StatusContext?, into c: CGContext) {
        let accent = RGB.live(status?.trackColor)
        if panel == 0 {
            let len = hud.lengthBars
            let lenText = abs(len.rounded() - len) < 0.05
                ? "\(Int(len.rounded())) bar\(Int(len.rounded()) == 1 ? "" : "s")"
                : String(format: "%.2g bars", len)
            let spanText = hud.startBar == hud.endBar ? "Bar \(hud.startBar)" : "Bars \(hud.startBar)–\(hud.endBar)"
            // The length shows on its D1–D4 button when it is a preset; the title names it only otherwise.
            let menu = status?.buttonMenu
            let lit = menu.map { m in m.active.compactMap { m.labels.indices.contains($0) ? m.labels[$0] : nil } } ?? []
            drawTitle(hud.looping ? "Loop · \(spanText)" : "Loop Off · \(spanText)", detail: lit.contains(lenText) ? "" : lenText, into: c)

            let area = box(12, 74, 456, 116)
            fill(area, .surface, radius: 8, into: c)
            drawPatternRuler(hud, accent: accent, status: status, strip: nil, into: c)
        } else {
            // Replace/Layer and Punch are lit on D6/D7 while PATTERN is held, so neither the title nor the status repeats them.
            drawTitle("Loop & Playhead", into: c)
            let cards: [(String, String, RGB)] = [
                ("Position", hud.startBar == hud.endBar ? "Bar \(hud.startBar)" : "\(hud.startBar)–\(hud.endBar)", .text),
                ("Start", "Bar \(hud.startBar)", .text),
                ("End", "Bar \(hud.endBar)", .text),
                ("Playhead", hud.playheadLabel, status?.playing == true ? .play : .text)
            ]
            for (col, card) in cards.enumerated() {
                drawPatternHUDCard(col: col, title: card.0, value: card.1, color: card.2,
                                   accent: accent, touched: status?.touchedKnobs.contains(col) == true, into: c)
            }
        }
        drawStatus(status, panel: panel, omit: ["Replace", "Layer", "Punch"], into: c)
    }

    private enum PlayheadUpdate {
        case strips([CGRect])
        case stepCells([Int])
        case patternCard
    }

    /// True when the only change since `previous` is a moving playhead, which redraws only its affected strips/cells.
    public func movesOnlyPlayhead(after previous: PanelFace?) -> Bool { playheadUpdate(after: previous) != nil }

    private func renderPlayheadChange(after previous: PanelFace?, into c: CGContext) -> [MK3DisplayProtocol.DirtyRect]? {
        guard let update = playheadUpdate(after: previous) else { return nil }
        switch update {
        case .strips(let strips):
            guard !strips.isEmpty else { return [] }
            let clipRects: [CGRect]
            if strips.count == 2,
               strips[0].minY == strips[1].minY, strips[0].maxY == strips[1].maxY,
               max(strips[0].minX, strips[1].minX) <= min(strips[0].maxX, strips[1].maxX) + 8 {
                clipRects = [strips[0].union(strips[1])]
            } else {
                clipRects = strips
            }
            if clipRects.count == 1 {
                c.clip(to: clipRects[0])
            } else {
                c.clip(to: clipRects)
            }
            let clip = StripClip(clipRects)
            switch self {
            case let .clipView(view?, beat, held, _, _, _):
                Self.drawClip(view, beat: beat, held: held, strip: clip, into: c)
            case let .controls(page, panel, st) where page.mode == "Arrange":
                if let data = page.arrange {
                    Self.drawArrangement(data, panel: panel, column: page.arrangementColumn,
                                         playheadLabel: page.arrangePlayheadLabel, status: st, strip: clip, into: c)
                }
            case let .controls(page, panel, st) where Self.hasStudioPlayhead(page, panel: panel):
                Self.drawStudioPlot(page, panel: panel, accent: RGB.live(st?.trackColor), status: st, strip: clip, into: c)
            case let .patternHUD(hud, 0, st):
                Self.drawPatternRuler(hud, accent: RGB.live(st?.trackColor), status: st, strip: clip, into: c)
            default:
                _ = render(into: c)
            }
            return strips.map(Self.dirty)
        case .stepCells(let indices):
            guard case let .controls(page, 0, st) = self,
                  let pads = page.pads, pads.count == 16 else { return [] }
            let lights = page.lights ?? []
            let velocities = page.velocities ?? []
            let accent = RGB.live(st?.trackColor)
            var regions = [MK3DisplayProtocol.DirtyRect]()
            for index in indices where (0..<16).contains(index) {
                let area = Self.stepCellRect(index).insetBy(dx: -1, dy: -1)
                Self.fill(area, .bg, into: c)
                Self.drawStepCell(index, pads: pads, lights: lights, velocities: velocities,
                                  stepPlayhead: page.stepPlayhead, accent: accent, into: c)
                regions.append(Self.dirty(area))
            }
            return regions
        case .patternCard:
            guard case let .patternHUD(hud, 1, st) = self else { return [] }
            let area = Self.patternPlayheadCardRect.insetBy(dx: -1, dy: -1)
            Self.fill(area, .bg, into: c)
            Self.drawPatternHUDCard(col: 3, title: "Playhead", value: hud.playheadLabel,
                                    color: st?.playing == true ? .play : .text,
                                    accent: RGB.live(st?.trackColor),
                                    touched: st?.touchedKnobs.contains(3) == true, into: c)
            return [Self.dirty(area)]
        }
    }

    private func playheadUpdate(after previous: PanelFace?) -> PlayheadUpdate? {
        guard status?.legend == nil, previous?.status?.legend == nil else { return nil }
        let regions: [Range<Int>]
        let top: Double, bottom: Double
        switch (self, previous) {
        case let (.clipView(a, beat, held, labels, active, st), .clipView(b, oldBeat, oldHeld, l, ac, s)):
            guard a?.rendersContent(as: b) ?? (b == nil), a?.showsRecording != true || held == oldHeld,
                  labels == l, active == ac, Self.statusEqualForPanel(st, s, panel: 1) else { return nil }
            let isAudio = a?.audio == true
            let width = !isAudio && a?.showsRecording == true && !held.isEmpty ? 6 : 2
            let maxX = isAudio ? 462 : (width == 6 ? 476 : 475)
            regions = [beat, oldBeat].map {
                guard let column = a?.column(at: $0) else { return 0..<0 }
                return column..<min(maxX, column + width)
            }
            (top, bottom) = isAudio ? (62, 190) : (54, 242)
        case let (.controls(a, p, st), .controls(b, q, s)) where a.mode == "Arrange" && b.mode == a.mode && p == q:
            let hudOn = st?.arrangeHudActive == true || s?.arrangeHudActive == true
            guard a.arrange?.rendersContent(as: b.arrange, includeKnobs: hudOn) ?? (b.arrange == nil),
                  !hudOn || a.arrangePlayheadLabel == b.arrangePlayheadLabel,
                  Self.panelSliceEqual(a.softLabels, b.softLabels, start: p * 4, count: 4),
                  Self.activeEqual(a.softActive, b.softActive, panel: p),
                  Self.statusEqualForPanel(st, s, panel: p) else { return nil }
            let wide = a.arrange?.wide == true
            regions = [a.arrangementColumn, b.arrangementColumn].map { Self.arrangementPlayhead($0, panel: p, wide: wide) }
            (top, bottom) = (32, hudOn ? 214 : 244)
        case let (.controls(a, p, st), .controls(b, q, s)) where p == q && Self.hasStudioPlayhead(a, panel: p) && Self.hasStudioPlayhead(b, panel: q) && a.workspace == b.workspace:
            var x = a, y = b
            x.eventsColumn = nil; y.eventsColumn = nil
            x.playheadClock = nil; y.playheadClock = nil
            guard x == y, Self.statusEqualForPanel(st, s, panel: p), st?.recording == s?.recording else { return nil }
            regions = [a.eventsColumn, b.eventsColumn].map { Self.eventsPlayhead($0, panel: p) }
            (top, bottom) = (66, 174)
        case let (.controls(a, 0, st), .controls(b, 0, s)) where a.mode == "Step" && b.mode == "Step":
            guard a.pads?.count == 16, a.pads == b.pads, a.lights == b.lights, a.velocities == b.velocities,
                  a.title == b.title, a.subtitle == b.subtitle,
                  Self.panelSliceEqual(a.softLabels, b.softLabels, start: 0, count: 4),
                  Self.activeEqual(a.softActive, b.softActive, panel: 0),
                  Self.statusEqualForPanel(st, s, panel: 0) else { return nil }
            guard a.stepPlayhead != b.stepPlayhead else { return .stepCells([]) }
            return .stepCells([b.stepPlayhead, a.stepPlayhead].compactMap { $0 })
        case let (.patternHUD(a, 0, st), .patternHUD(b, 0, s)):
            var x = a
            x.playhead = b.playhead
            x.playheadLabel = b.playheadLabel
            guard x == b, Self.patternHUDStatusEqual(st, s, panel: 0) else { return nil }
            regions = [a.playheadColumn, b.playheadColumn].map { $0.map { $0..<($0 + 2) } ?? 0..<0 }
            (top, bottom) = (82, 182)
        case let (.patternHUD(a, 1, st), .patternHUD(b, 1, s)):
            var x = a
            x.playhead = b.playhead
            x.playheadLabel = b.playheadLabel
            guard x == b, Self.patternHUDStatusEqual(st, s, panel: 1) else { return nil }
            return a.playheadLabel == b.playheadLabel ? .strips([]) : .patternCard
        default: return nil
        }
        guard regions.first != regions.last else { return .strips([]) }
        return .strips(regions.filter { !$0.isEmpty }.map {
            Self.box(Double($0.lowerBound), top, Double($0.count), bottom - top)
        })
    }
}

// MARK: - Pigments editor

extension PanelFace {
    /// Mod source colours by catalog group: keyboard pink, envelopes orange, LFOs yellow, Functions green, Random
    /// purple, Combinate red, macros cyan.
    static func sourceColor(_ group: String) -> RGB {
        switch group {
        case "key": return RGB(0xFF6FB5)
        case "env": return RGB(0xFF9A3C)
        case "lfo": return RGB(0xF2D338)
        case "func": return RGB(0x4FD47A)
        case "rand": return RGB(0xA77BFF)
        case "comb": return RGB(0xFF5A5A)
        case "macro": return RGB(0x3FD0E8)
        default: return .secondary
        }
    }

    /// Where the Phase 5 drawings go: left display, below the section title.
    static let pigmentsVisualizationRect = box(4, 92, 472, 148)

    /// Draws one dial: a track and a value arc. `bipolar` fills from the middle.
    private static func drawDial(center: CGPoint, radius: CGFloat, norm: Double, bipolar: Bool, accent: RGB,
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

    /// One arc per routed source (at most four), outside the dial: from the knob's value by the route's depth, so a route of
    /// -50 % reaches back half the range and +100 % to the end. Bipolar around 0.5: the matrix stores 0.5 as no modulation.
    /// A route with no depth yet shows as a dot at the knob's value. Staged routes are dashed.
    static func drawModRings(_ rings: [PigmentsEditorView.Ring], center: CGPoint, norm: Double, into c: CGContext) {
        guard !rings.isEmpty else { return }
        let start: CGFloat = 5 * .pi / 4, sweep: CGFloat = 3 * .pi / 2
        let n = max(0, min(1, CGFloat(norm)))
        c.saveGState()
        c.setLineCap(.round)
        for (i, ring) in rings.prefix(4).enumerated() {
            let color = sourceColor(ring.color)
            // Kept clear of the label above the dial: four rings end 27 px out.
            let radius = 20.5 + CGFloat(i) * 2.2
            let depth = CGFloat((ring.amount - 0.5) * 2)
            let end = max(0, min(1, n + depth))
            c.setStrokeColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
            c.setLineWidth(2)
            c.setLineDash(phase: 0, lengths: ring.staged ? [3, 2] : [])
            if abs(end - n) < 0.01 {
                let a = start - n * sweep
                c.setFillColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
                c.fillEllipse(in: CGRect(x: center.x + radius * cos(a) - 1.5, y: center.y + radius * sin(a) - 1.5, width: 3, height: 3))
            } else {
                c.addArc(center: center, radius: radius, startAngle: start - n * sweep, endAngle: start - end * sweep, clockwise: end > n)
                c.strokePath()
            }
        }
        c.restoreGState()
    }

    private static func drawEditorTile(_ tile: PigmentsEditorView.Tile, col: Int, row: Int, touched: Bool, accent: RGB, into c: CGContext) {
        let x = CGFloat(4 + col * 118)
        let top = CGFloat(36 + row * 90)
        let card = box(x, top, 114, 86)
        let cx = card.midX
        switch tile.state {
        case .empty:
            fill(card, .surface.mixed(into: .bg, 0.35), radius: 8, into: c)
        case .hidden:
            fill(card, .bg, radius: 8, into: c)
            stroke(card, tile.target ? .ring : .high, radius: 8, width: 1.5, into: c)
            text(tile.label, cx, top + 17, size: 12, weight: .medium, color: .tertiary, width: 104, align: .center, into: c)
            text("Not in window", cx, top + 52, size: 12, weight: .medium, color: .tertiary, width: 104, align: .center, into: c)
            if !tile.value.isEmpty {
                text(tile.value, cx, top + 70, size: 11, weight: .semibold, width: 104, align: .center, into: c)
            } else if !tile.rings.isEmpty {
                let routes = tile.rings.count == 1 ? "1 route" : "\(tile.rings.count) routes"
                text(routes, cx, top + 70, size: 11, weight: .medium, color: .secondary, width: 104, align: .center, into: c)
            } else {
                text("D8 adds it", cx, top + 70, size: 11, weight: .medium, color: .tertiary, width: 104, align: .center, into: c)
            }
        case .live:
            fill(card, touched || tile.target ? .high : .surface, radius: 8, into: c)
            text(tile.label, cx, top + 17, size: 12, weight: touched ? .semibold : .medium,
                 color: touched ? .text : .secondary, width: 104, align: .center, into: c)
            let center = CGPoint(x: cx, y: H - (top + 48))
            drawDial(center: center, radius: 18, norm: tile.norm, bipolar: tile.bipolar,
                     accent: accent, track: touched ? .ring : .high, width: 4, into: c)
            drawModRings(tile.rings, center: center, norm: tile.norm, into: c)
            text(tile.value, cx, top + 81, size: touched ? 15 : 14, weight: .semibold, width: 106, align: .center, into: c)
        }
        if tile.state != .empty {
            fill(box(x + 5, top + 24, 18, 18), touched ? accent : .high, radius: 5, into: c)
            text(String(row * 4 + col + 1), x + 14, top + 37, size: 12, weight: .bold,
                 color: touched ? accent.foreground : .secondary, align: .center, into: c)
        }
    }

    private static func drawVisualization(_ viz: PigmentsEditorView.Visualization, accent: RGB, into c: CGContext) {
        let area = pigmentsVisualizationRect
        fill(area, .surface, radius: 8, into: c)
        let hex = UInt32(max(0, min(1, accent.r)) * 255 + 0.5) << 16 | UInt32(max(0, min(1, accent.g)) * 255 + 0.5) << 8
            | UInt32(max(0, min(1, accent.b)) * 255 + 0.5)
        if PigmentsDrawings.draw(viz.drawing, title: viz.title, detail: viz.detail, in: area, accent: hex, into: c) { return }
        text(viz.title, area.midX, 148, size: 24, weight: .bold, width: 440, align: .center, into: c)
        text(viz.detail, area.midX, 176, size: 14, weight: .medium, color: .secondary, width: 440, align: .center, into: c)
    }

    private static func drawEditorMenu(_ view: PigmentsEditorView, into c: CGContext) {
        text(view.menuTitle ?? "", 12, 106, size: 13, weight: .semibold, color: .secondary, width: 456, into: c)
        let visible = 5
        let selected = view.menuRows.firstIndex { $0.selected } ?? 0
        let first = max(0, min(max(0, view.menuRows.count - visible), selected - visible + 1))
        for (i, row) in view.menuRows.dropFirst(first).prefix(visible).enumerated() {
            let top = CGFloat(114 + i * 23)
            if row.selected { fill(box(4, top, 472, 22), .high, radius: 5, into: c) }
            let trailing = row.detail.isEmpty ? 0 : text(row.detail, 462, top + 16, size: 13, weight: .medium,
                                                         color: row.staged ? .mute : .secondary, width: 230, align: .right, into: c) + 12
            text(row.title, 14, top + 16, size: 15, weight: row.selected ? .semibold : .medium,
                 color: row.selected ? .text : .secondary, width: 440 - trailing, into: c)
        }
    }

    private static func drawModGrid(_ view: PigmentsEditorView, into c: CGContext) {
        text("Mod assign · " + (view.modTarget ?? "no knob touched"), 12, 102, size: 14, weight: .semibold,
             width: 340, into: c)
        if view.modPages > 1 {
            text("Sources \(view.modPage + 1) of \(view.modPages)", 468, 102, size: 12, weight: .medium,
                 color: .tertiary, width: 130, align: .right, into: c)
        }
        for index in view.chips.indices {
            // Pad 1 is bottom-left, so the first four chips go on the bottom row.
            let col = index % 4, row = 3 - index / 4
            let x = CGFloat(4 + col * 118), top = CGFloat(108 + row * 30)
            let chip = view.chips[index]
            guard !chip.label.isEmpty else { continue }
            let color = sourceColor(chip.color)
            fill(box(x, top, 114, 27), chip.routed ? color : color.mixed(into: .bg, 0.22), radius: 6, into: c)
            if chip.active { stroke(box(x, top, 114, 27), .text, radius: 6, width: 2, into: c) }
            let ink: RGB = chip.routed ? color.foreground : .text
            text(chip.label, x + 8, top + 18, size: 12, weight: .semibold, color: ink,
                 width: chip.amount.isEmpty ? 98 : 62, into: c)
            if !chip.amount.isEmpty {
                text(chip.amount, x + 106, top + 18, size: 12, weight: .semibold, color: ink, width: 40, align: .right, into: c)
            }
        }
    }

    private func renderPigmentsChanges(after previous: PanelFace?, into c: CGContext) -> [MK3DisplayProtocol.DirtyRect]? {
        guard case let .pigmentsEditor(view, panel, status) = self,
              case let .pigmentsEditor(old, priorPanel, priorStatus) = previous, panel == priorPanel,
              status?.legend == nil else { return nil }
        var comparableStatus = priorStatus
        comparableStatus?.touchedKnobs = status?.touchedKnobs ?? []
        guard Self.statusEqualForPanel(status, comparableStatus, panel: panel) else { return nil }

        var comparable = old
        comparable.tiles = view.tiles
        comparable.visualization = view.visualization
        guard comparable == view else { return nil }
        let accent = RGB.live(status?.trackColor)
        if panel == 0 {
            guard view.menuTitle == nil, view.modTarget == nil, view.chips.isEmpty,
                  view.visualization != old.visualization else { return [] }
            let area = Self.pigmentsVisualizationRect
            Self.fill(area, .bg, into: c)
            Self.drawVisualization(view.visualization, accent: accent, into: c)
            return [Self.dirty(area)]
        }
        guard view.tiles.count == old.tiles.count else { return nil }
        var regions = [MK3DisplayProtocol.DirtyRect]()
        for (i, tile) in view.tiles.prefix(8).enumerated() {
            let touched = status?.touchedKnobs.contains(i) == true
            guard tile != old.tiles[i] || touched != (priorStatus?.touchedKnobs.contains(i) == true) else { continue }
            let col = i % 4, row = i / 4
            let area = Self.box(CGFloat(4 + col * 118), CGFloat(36 + row * 90), 114, 86).insetBy(dx: -1, dy: -1)
            Self.fill(area, .bg, into: c)
            Self.drawEditorTile(tile, col: col, row: row, touched: touched, accent: accent, into: c)
            regions.append(Self.dirty(area))
        }
        return regions
    }

    private func renderPigmentsEditor(view: PigmentsEditorView, panel: Int, status: StatusContext?, into c: CGContext) {
        let accent = RGB.live(status?.trackColor)
        let start = panel * 4
        let labels = Array(view.buttonLabels.dropFirst(start).prefix(4))
        var active: Set<Int> = view.activeButton.map { ($0 >= start && $0 < start + 4) ? [$0 - start] : [] } ?? []
        if panel == 1 && view.d8Highlighted { active.insert(3) }
        if let r = status?.noteRepeat {
            // Note Repeat takes D1-D8 while it is on.
            let buttons = Self.repeatButtons(r, panel: panel)
            Self.drawButtons(buttons.0, active: buttons.1, into: c)
        } else {
            Self.drawButtons(labels, active: active, into: c)
        }

        if panel == 0 {
            for (i, group) in view.groups.prefix(4).enumerated() {
                let x = CGFloat(4 + i * 118)
                if i == view.activeGroup {
                    Self.fill(Self.box(x, 34, 114, 20), .high, radius: 5, into: c)
                    Self.text(group, x + 57, 49, size: 12.5, weight: .semibold, width: 104, align: .center, into: c)
                } else {
                    Self.text(group, x + 57, 49, size: 12.5, weight: .medium, color: .tertiary, width: 104, align: .center, into: c)
                }
            }
            let detail = Self.measure(view.sectionDetail, size: 13, weight: .medium)
            Self.text(view.sectionDetail, 468, 80, size: 13, weight: .medium, color: .secondary, width: 230, align: .right, into: c)
            Self.text(view.sectionTitle, 12, 80, size: 20, weight: .semibold, width: 440 - min(230, detail), into: c)
            if view.modTarget != nil || !view.chips.isEmpty {
                Self.drawModGrid(view, into: c)
                Self.text(view.modRoutes, 12, 242, size: 12, weight: .medium, color: .secondary, width: 456, into: c)
            } else if view.menuTitle != nil {
                Self.drawEditorMenu(view, into: c)
            } else {
                Self.drawVisualization(view.visualization, accent: accent, into: c)
            }
        } else {
            for (i, tile) in view.tiles.prefix(8).enumerated() {
                Self.drawEditorTile(tile, col: i % 4, row: i / 4, touched: status?.touchedKnobs.contains(i) == true,
                                    accent: accent, into: c)
            }
            if let blend = view.blend {
                Self.fill(Self.box(12, 217, 456, 6), .high, radius: 3, into: c)
                Self.fill(Self.box(12, 217, max(6, 456 * CGFloat(max(0, min(1, blend.fraction)))), 6), accent, radius: 3, into: c)
                Self.text(blend.label, 240, 240, size: 13, weight: .semibold, width: 456, align: .center, into: c)
            } else {
                Self.text(view.footer, 12, 240, size: 13, weight: .medium,
                          color: view.footerWarning ? .mute : .secondary, width: 456, into: c)
            }
        }
        Self.drawStatus(status, panel: panel, into: c)
    }
}
