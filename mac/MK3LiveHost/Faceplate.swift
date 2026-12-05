import AppKit

/// One physical control drawn the way it looks on the MK3: backlit rubber keys, pads, knobs and the strip.
/// Verified controls light up, as the hardware does when a key is active.
final class HardwareKey: NSButton {
    enum Shape { case key, pad, knob, knobTouch, encoder, encoderTouch, encoderPush, arrow(Direction), strip }
    enum Direction { case up, down, left, right }
    enum Light { case off, partial, on }

    let shape: Shape
    var legend: String
    var light = Light.off { didSet { if light != oldValue { needsDisplay = true } } }
    var selected = false { didSet { if selected != oldValue { needsDisplay = true } } }
    /// Pads glow in colour; keys glow white.
    var tint = NSColor.white

    init(_ shape: Shape, legend: String, frame: NSRect) {
        self.shape = shape
        self.legend = legend
        super.init(frame: frame)
        isBordered = false
        title = legend
        imagePosition = .noImage
        focusRingType = .none
        setButtonType(.momentaryChange)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { frame.size }

    // MARK: Geometry

    private var ring: CGFloat { bounds.width / 2 }
    private var center: NSPoint { NSPoint(x: bounds.midX, y: bounds.midY) }

    /// Rings and arrows answer only inside their own shape, so stacked controls stay separately clickable.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let local = superview.map({ convert(point, from: $0) }), bounds.contains(local) else { return nil }
        let d = hypot(local.x - center.x, local.y - center.y)
        switch shape {
        case .knob, .encoderPush: return d <= ring ? self : nil
        case .encoder: return d <= ring ? self : nil
        case .knobTouch, .encoderTouch: return d <= ring && d >= ring - Self.halo ? self : nil
        default: return self
        }
    }

    static let halo: CGFloat = 9

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        switch shape {
        case .key: drawKey()
        case .pad: drawPad()
        case .knob: drawKnob(bounds, indicator: true)
        case .encoder: drawKnob(bounds, indicator: true, large: true)
        case .encoderPush: drawPush()
        case .knobTouch, .encoderTouch: drawHalo()
        case .arrow(let direction): drawArrow(direction)
        case .strip: drawStrip()
        }
    }

    private var glow: NSColor {
        switch light {
        case .off: return .clear
        case .partial: return Theme.accent
        case .on: return tint
        }
    }

    private func selectionRing(_ path: NSBezierPath) {
        guard selected else { return }
        NSColor.controlAccentColor.setStroke()
        path.lineWidth = 2
        path.stroke()
    }

    private func drawKey() {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let body = NSBezierPath(roundedRect: rect, xRadius: 2.5, yRadius: 2.5)
        // Rubber stays dark; the backlight shows through the legend and warms the key a little.
        let base = NSColor(white: light == .off ? 0.165 : 0.185, alpha: 1)
        NSGradient(starting: base.highlight(withLevel: 0.05)!, ending: base.shadow(withLevel: 0.15)!)!
            .draw(in: body, angle: 90)
        if light != .off {
            NSGradient(starting: glow.withAlphaComponent(0.1), ending: glow.withAlphaComponent(0))!
                .draw(in: body, relativeCenterPosition: .zero)
        }
        NSColor(white: 0, alpha: 0.6).setStroke()
        body.lineWidth = 1
        body.stroke()
        let text: NSColor = light == .off ? NSColor(white: 0.5, alpha: 1) : glow
        drawLegend(in: rect, color: text, glows: light != .off)
        if light != .off && legend.isEmpty {
            // Blank screen buttons light as a bar.
            glow.withAlphaComponent(0.7).setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: rect.width * 0.3, dy: rect.height / 2 - 1.5), xRadius: 1.5, yRadius: 1.5).fill()
        }
        selectionRing(NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3))
    }

    private func drawLegend(in rect: NSRect, color: NSColor, glows: Bool, size: CGFloat? = nil) {
        guard !legend.isEmpty else { return }
        let fontSize = size ?? min(9.5, max(7.5, rect.height * 0.36))
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byClipping
        let shadow = NSShadow()
        shadow.shadowColor = glows ? color.withAlphaComponent(0.8) : .clear
        shadow.shadowBlurRadius = glows ? 6 : 0
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: fontSize, weight: .semibold),
            .foregroundColor: color, .paragraphStyle: style, .kern: 0.4, .shadow: shadow
        ]
        let string = NSAttributedString(string: legend, attributes: attributes)
        let height = string.size().height
        string.draw(in: NSRect(x: rect.minX + 2, y: rect.midY - height / 2, width: rect.width - 4, height: height))
    }

    private func drawPad() {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let body = NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4)
        if light == .off {
            NSGradient(starting: NSColor(white: 0.2, alpha: 1), ending: NSColor(white: 0.14, alpha: 1))!.draw(in: body, angle: 90)
        } else {
            let color = light == .on ? tint : Theme.accent
            let lit = color.blended(withFraction: light == .on ? 0.15 : 0.5, of: .black)!
            NSGradient(colors: [lit.highlight(withLevel: 0.25)!, lit, lit.shadow(withLevel: 0.3)!],
                       atLocations: [0, 0.45, 1], colorSpace: .sRGB)!.draw(in: body, relativeCenterPosition: .zero)
        }
        // A faint top lip catches the light, like the pad's moulded edge.
        NSColor(white: 1, alpha: light == .off ? 0.06 : 0.25).setStroke()
        let lip = NSBezierPath()
        lip.move(to: NSPoint(x: rect.minX + 4, y: rect.minY + 1))
        lip.line(to: NSPoint(x: rect.maxX - 4, y: rect.minY + 1))
        lip.stroke()
        NSColor(white: 0, alpha: 0.7).setStroke()
        body.lineWidth = 1
        body.stroke()
        let number = NSAttributedString(string: legend, attributes: [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 9, weight: .medium),
            .foregroundColor: light == .off ? NSColor(white: 1, alpha: 0.28) : NSColor(white: 0, alpha: 0.55)
        ])
        number.draw(at: NSPoint(x: rect.minX + 6, y: rect.minY + 4))
        selectionRing(NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5))
    }

    private func drawKnob(_ rect: NSRect, indicator: Bool, large: Bool = false) {
        let r = rect.width / 2 - 1
        let c = center
        // Knurled skirt
        let skirt = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        NSColor(white: 0.09, alpha: 1).setFill()
        skirt.fill()
        let teeth = large ? 48 : 28
        NSColor(white: 0.2, alpha: 1).setStroke()
        for i in 0..<teeth {
            let a = CGFloat(i) / CGFloat(teeth) * 2 * .pi
            let tick = NSBezierPath()
            tick.move(to: NSPoint(x: c.x + cos(a) * (r - 3), y: c.y + sin(a) * (r - 3)))
            tick.line(to: NSPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r))
            tick.lineWidth = 0.8
            tick.stroke()
        }
        // Cap
        let capR = r - 4
        let cap = NSBezierPath(ovalIn: NSRect(x: c.x - capR, y: c.y - capR, width: capR * 2, height: capR * 2))
        NSGradient(starting: NSColor(white: 0.28, alpha: 1), ending: NSColor(white: 0.12, alpha: 1))!
            .draw(in: cap, relativeCenterPosition: NSPoint(x: -0.3, y: -0.5))
        NSColor(white: 0, alpha: 0.6).setStroke()
        cap.stroke()
        if indicator && !large {
            let line = NSBezierPath()
            let a = -CGFloat.pi / 2 - 0.6
            line.move(to: NSPoint(x: c.x + cos(a) * capR * 0.35, y: c.y + sin(a) * capR * 0.35))
            line.line(to: NSPoint(x: c.x + cos(a) * capR * 0.92, y: c.y + sin(a) * capR * 0.92))
            line.lineWidth = 2
            line.lineCapStyle = .round
            (light == .off ? NSColor(white: 0.85, alpha: 1) : glow).setStroke()
            line.stroke()
        }
        if light != .off {
            glow.withAlphaComponent(0.9).setStroke()
            let lit = NSBezierPath(ovalIn: NSRect(x: c.x - r + 0.5, y: c.y - r + 0.5, width: r * 2 - 1, height: r * 2 - 1))
            lit.lineWidth = 1.5
            lit.stroke()
        }
        selectionRing(NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5)))
    }

    private func drawPush() {
        let r = ring - 1
        let c = center
        let cap = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        NSGradient(starting: NSColor(white: 0.24, alpha: 1), ending: NSColor(white: 0.15, alpha: 1))!
            .draw(in: cap, relativeCenterPosition: NSPoint(x: 0, y: -0.4))
        NSColor(white: 0, alpha: 0.7).setStroke()
        cap.stroke()
        if light != .off {
            glow.setStroke()
            cap.lineWidth = 1.5
            cap.stroke()
        }
        selectionRing(NSBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5)))
    }

    private func drawHalo() {
        let r = ring - 1
        let c = center
        let outer = NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        let color = light == .off ? NSColor(white: 1, alpha: 0.07) : glow.withAlphaComponent(light == .on ? 0.55 : 0.45)
        color.setStroke()
        outer.lineWidth = 2
        outer.stroke()
        selectionRing(outer)
    }

    private func drawArrow(_ direction: Direction) {
        let rect = bounds.insetBy(dx: 3, dy: 3)
        let path = NSBezierPath()
        switch direction {
        case .up:
            path.move(to: NSPoint(x: rect.midX, y: rect.minY)); path.line(to: NSPoint(x: rect.maxX, y: rect.maxY))
            path.line(to: NSPoint(x: rect.minX, y: rect.maxY))
        case .down:
            path.move(to: NSPoint(x: rect.midX, y: rect.maxY)); path.line(to: NSPoint(x: rect.maxX, y: rect.minY))
            path.line(to: NSPoint(x: rect.minX, y: rect.minY))
        case .left:
            path.move(to: NSPoint(x: rect.minX, y: rect.midY)); path.line(to: NSPoint(x: rect.maxX, y: rect.minY))
            path.line(to: NSPoint(x: rect.maxX, y: rect.maxY))
        case .right:
            path.move(to: NSPoint(x: rect.maxX, y: rect.midY)); path.line(to: NSPoint(x: rect.minX, y: rect.minY))
            path.line(to: NSPoint(x: rect.minX, y: rect.maxY))
        }
        path.close()
        let fill = light == .off ? NSColor(white: 0.32, alpha: 1) : glow
        if light != .off {
            let shadow = NSShadow()
            shadow.shadowColor = glow
            shadow.shadowBlurRadius = 5
            shadow.set()
        }
        fill.setFill()
        path.fill()
        NSShadow().set()
        selectionRing(NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3))
    }

    private func drawStrip() {
        let rect = bounds.insetBy(dx: 1, dy: 1)
        let body = NSBezierPath(roundedRect: rect, xRadius: 2, yRadius: 2)
        NSColor(white: 0.07, alpha: 1).setFill()
        body.fill()
        NSColor(white: 0, alpha: 0.8).setStroke()
        body.stroke()
        // The strip's row of LEDs
        let count = 25
        let step = (rect.width - 16) / CGFloat(count - 1)
        for i in 0..<count {
            let x = rect.minX + 8 + CGFloat(i) * step
            let dot = NSBezierPath(ovalIn: NSRect(x: x - 1.5, y: rect.midY - 1.5, width: 3, height: 3))
            (light == .off ? NSColor(white: 1, alpha: 0.12) : glow.withAlphaComponent(0.4 + 0.6 * CGFloat(i) / CGFloat(count))).setFill()
            dot.fill()
        }
        selectionRing(NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3))
    }
}

/// The MK3's anodised top plate, drawn behind its controls.
final class FaceplateView: NSView {
    static let design = NSSize(width: 920, height: 786)
    static let body = NSRect(x: 0, y: 36, width: 920, height: 750)

    let screens = [NSImageView(), NSImageView()]

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        // Rear panel, seen just behind the top edge.
        let rear = NSBezierPath(roundedRect: NSRect(x: 40, y: 0, width: Self.design.width - 80, height: 52), xRadius: 3, yRadius: 3)
        NSColor(white: 0.075, alpha: 1).setFill()
        rear.fill()

        let body = NSBezierPath(roundedRect: Self.body, xRadius: 8, yRadius: 8)
        NSGradient(starting: NSColor(srgbRed: 0.135, green: 0.135, blue: 0.145, alpha: 1),
                   ending: NSColor(srgbRed: 0.095, green: 0.095, blue: 0.105, alpha: 1))!.draw(in: body, angle: 90)
        NSColor(white: 1, alpha: 0.07).setStroke()
        let edge = NSBezierPath()
        edge.move(to: NSPoint(x: 8, y: Self.body.minY + 0.5))
        edge.line(to: NSPoint(x: Self.body.maxX - 8, y: Self.body.minY + 0.5))
        edge.stroke()
        NSColor(white: 0, alpha: 0.9).setStroke()
        body.stroke()

        // Sunken wells around the screens and the pad grid.
        for well in [Layout.screenWell, Layout.padWell] {
            let path = NSBezierPath(roundedRect: well, xRadius: 3, yRadius: 3)
            NSColor(white: 0.055, alpha: 1).setFill()
            path.fill()
            NSColor(white: 1, alpha: 0.04).setStroke()
            path.stroke()
        }
        for screen in Layout.screens {
            NSColor.black.setFill()
            NSBezierPath(rect: screen).fill()
        }
        // Printed rear legends
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 8, weight: .semibold), .foregroundColor: NSColor(white: 0.45, alpha: 1), .kern: 0.4
        ]
        for (title, x) in Layout.rearLegends {
            let string = NSAttributedString(string: title, attributes: attributes)
            string.draw(at: NSPoint(x: x - string.size().width - 16, y: 13))
        }
    }

    /// Positions in design points, measured from the hardware and viewed from the player.
    enum Layout {
        static let top: CGFloat = body.minY
        static let screenWell = NSRect(x: 206, y: top + 50, width: 696, height: 206)
        static let screens = [NSRect(x: 214, y: top + 58, width: 336, height: 190),
                              NSRect(x: 558, y: top + 58, width: 336, height: 190)]
        static let padWell = NSRect(x: 554, y: top + 374, width: 344, height: 344)
        static let rearLegends: [(String, CGFloat)] = [("PHONES", 620), ("VOLUME", 730), ("MIC GAIN", 850)]
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        for (screen, rect) in zip(screens, Layout.screens) where screen.superview == nil {
            screen.frame = rect
            screen.imageScaling = .scaleProportionallyUpOrDown
            addSubview(screen)
        }
    }
}

/// Scales the faceplate to whatever room the window gives it.
final class FaceplateStage: NSView {
    let plate = FaceplateView(frame: NSRect(origin: .zero, size: FaceplateView.design))
    private let margin: CGFloat = 20

    override init(frame: NSRect) {
        super.init(frame: frame)
        addSubview(plate)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let design = FaceplateView.design
        let room = bounds.insetBy(dx: margin, dy: margin)
        let scale = max(0.3, min(room.width / design.width, room.height / design.height))
        let size = NSSize(width: design.width * scale, height: design.height * scale)
        plate.frame = NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                             width: size.width, height: size.height)
        plate.bounds = NSRect(origin: .zero, size: design)
    }
}
