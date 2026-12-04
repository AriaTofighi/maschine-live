import AppKit

enum Theme {
    static let window = NSColor(srgbRed: 0.071, green: 0.071, blue: 0.078, alpha: 1)
    static let stage = NSColor(srgbRed: 0.035, green: 0.035, blue: 0.039, alpha: 1)
    static let card = NSColor(srgbRed: 0.106, green: 0.106, blue: 0.118, alpha: 1)
    static let stroke = NSColor(white: 1, alpha: 0.07)
    static let primaryText = NSColor(white: 1, alpha: 0.92)
    static let secondaryText = NSColor(white: 1, alpha: 0.55)
    static let tertiaryText = NSColor(white: 1, alpha: 0.34)
    static let accent = NSColor(srgbRed: 1.0, green: 0.55, blue: 0.2, alpha: 1)
    static let idle = NSColor(white: 1, alpha: 0.24)
}

/// A filled, rounded rectangle with a hairline border.
class Surface: NSView {
    private let fill: NSColor
    private let radius: CGFloat
    private let border: Bool

    init(fill: NSColor, radius: CGFloat, border: Bool = true) {
        self.fill = fill
        self.radius = radius
        self.border = border
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) { fatalError() }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = fill.cgColor
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = border ? 1 : 0
        layer?.borderColor = Theme.stroke.cgColor
    }
}

/// A titled group of related controls.
final class Card: Surface {
    let content = NSStackView()

    init(_ title: String, rows: [NSView]) {
        super.init(fill: Theme.card, radius: 12)
        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = 12
        content.translatesAutoresizingMaskIntoConstraints = false
        content.setHuggingPriority(.defaultHigh, for: .vertical)
        content.addArrangedSubview(Text.section(title))
        content.setCustomSpacing(14, after: content.arrangedSubviews[0])
        for row in rows {
            content.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: content.widthAnchor).isActive = true
        }
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: 16),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 18),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -18),
            content.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -16)
        ])
        let snug = content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -16)
        snug.priority = .init(200)
        snug.isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
}

enum Text {
    static func label(_ string: String = "", size: CGFloat = 13, weight: NSFont.Weight = .regular,
                      color: NSColor = Theme.primaryText) -> NSTextField {
        let field = NSTextField(labelWithString: string)
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = color
        field.lineBreakMode = .byTruncatingTail
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    static func caption(_ string: String = "") -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: string)
        field.font = .systemFont(ofSize: 11.5)
        field.textColor = Theme.secondaryText
        field.isSelectable = false
        return field
    }

    static func section(_ string: String) -> NSTextField {
        let field = NSTextField(labelWithString: "")
        field.attributedStringValue = NSAttributedString(string: string.uppercased(), attributes: [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .semibold),
            .foregroundColor: Theme.tertiaryText,
            .kern: 1.1
        ])
        return field
    }
}

enum Controls {
    /// A button whose title stays available to accessibility and tests when only its symbol is drawn.
    static func symbol(_ name: String, title: String, target: AnyObject?, action: Selector,
                       size: NSControl.ControlSize = .large, showsTitle: Bool = false) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.image = NSImage(systemSymbolName: name, accessibilityDescription: title)
        button.imagePosition = showsTitle ? .imageLeading : .imageOnly
        button.controlSize = size
        button.bezelStyle = .push
        if !showsTitle { button.toolTip = title }
        return button
    }

    static func push(_ title: String, target: AnyObject?, action: Selector,
                     size: NSControl.ControlSize = .regular) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.controlSize = size
        button.bezelStyle = .push
        return button
    }

    static func row(_ title: String, _ trailing: [NSView], secondary: Bool = false) -> NSStackView {
        let label = Text.label(title, color: secondary ? Theme.secondaryText : Theme.primaryText)
        return row(label, trailing)
    }

    static func row(_ leading: NSView, _ trailing: [NSView]) -> NSStackView {
        leading.setContentCompressionResistancePriority(.defaultHigh, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [leading, spacer] + trailing)
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        return row
    }

    static func hstack(_ views: [NSView], spacing: CGFloat = 8) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = spacing
        return stack
    }

    /// A vertical stack whose children span its full width, inside the given margins.
    static func column(_ views: [NSView], spacing: CGFloat, insets: NSEdgeInsets) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        stack.edgeInsets = insets
        for view in views {
            view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -(insets.left + insets.right)).isActive = true
        }
        return stack
    }

    /// Centres a view horizontally within whatever width it is given.
    static func centered(_ view: NSView) -> NSStackView {
        let stack = NSStackView()
        stack.orientation = .horizontal
        stack.addView(view, in: .center)
        return stack
    }

    /// Gives buttons in a row equal widths.
    static func equalWidths(_ views: [NSView]) {
        guard let first = views.first else { return }
        for view in views.dropFirst() { view.widthAnchor.constraint(equalTo: first.widthAnchor).isActive = true }
    }
}

/// A connection indicator: a coloured dot and a name, either in its own capsule or as a row label.
final class StatusPill: Surface {
    enum State { case idle, pending, active, fault }

    private let dot = NSView()
    private let name: NSTextField
    private let capsule: Bool

    var state = State.idle { didSet { refresh() } }

    init(_ title: String, capsule: Bool = true) {
        self.capsule = capsule
        name = capsule ? Text.label(title, size: 11.5, weight: .medium, color: Theme.secondaryText) : Text.label(title)
        super.init(fill: capsule ? NSColor(white: 1, alpha: 0.045) : .clear, radius: 11, border: capsule)
        dot.wantsLayer = true
        dot.layer?.cornerRadius = 3.5
        dot.translatesAutoresizingMaskIntoConstraints = false
        let stack = Controls.hstack([dot, name], spacing: capsule ? 6 : 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            dot.widthAnchor.constraint(equalToConstant: 7),
            dot.heightAnchor.constraint(equalToConstant: 7),
            heightAnchor.constraint(equalToConstant: 22),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: capsule ? 9 : 0),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: capsule ? -10 : 0),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        refresh()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        let color: NSColor
        switch state {
        case .idle: color = Theme.idle
        case .pending: color = .systemOrange
        case .active: color = .systemGreen
        case .fault: color = .systemRed
        }
        dot.layer?.backgroundColor = color.cgColor
        if capsule { name.textColor = state == .idle ? Theme.secondaryText : Theme.primaryText }
        let detail = toolTip.map { " · " + $0 } ?? ""
        setAccessibilityLabel(name.stringValue + detail)
    }

    override var toolTip: String? { didSet { refresh() } }
}

/// The window background, which also lets the window be dragged from empty space.
final class Backdrop: NSView {
    override var wantsUpdateLayer: Bool { true }
    override func updateLayer() { layer?.backgroundColor = Theme.window.cgColor }
    override var mouseDownCanMoveWindow: Bool { true }
}

/// A live mirror of one hardware display.
final class DisplayPreview: NSImageView {
    init(label: String) {
        super.init(frame: .zero)
        imageScaling = .scaleProportionallyUpOrDown
        wantsLayer = true
        layer?.cornerRadius = 5
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.cgColor
        translatesAutoresizingMaskIntoConstraints = false
        setAccessibilityLabel(label)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 432),
            heightAnchor.constraint(equalTo: widthAnchor, multiplier: 272.0 / 480.0)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var mouseDownCanMoveWindow: Bool { true }
}
