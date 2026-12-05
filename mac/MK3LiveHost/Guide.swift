import AppKit

enum PageGuide {
    struct Page {
        let name: String
        let button: String
        let summary: String
    }

    static let pages = [
        Page(name: "Drum", button: "PAD MODE",
             summary: "Play the armed Drum Rack. The left display shows its pads, the right one the pad you last played."),
        Page(name: "Mixer", button: "MIXER",
             summary: "Volume, pan and sends for eight tracks at a time. The top buttons select tracks or toggle Mute, Solo and Arm."),
        Page(name: "Device", button: "PLUG-IN",
             summary: "Edit the selected device's parameters or Rack macros with the eight knobs."),
        Page(name: "Session", button: "SCENE",
             summary: "Launch clips from a 4 × 4 block of the Session view. The top buttons launch scenes and stop tracks."),
        Page(name: "Keys", button: "KEYBOARD",
             summary: "Play melodies with the pads laid out in a key and scale."),
        Page(name: "Step", button: "STEP",
             summary: "Program notes into the selected MIDI clip one step at a time."),
        Page(name: "Browser", button: "BROWSER",
             summary: "Find and preview samples and presets from Places and your User Library, then load them.")
    ]

    static func summary(for mode: String) -> String? {
        pages.first { $0.name == mode }?.summary
    }
}

/// A small label styled like a hardware button legend.
final class KeyBadge: Surface {
    init(_ title: String) {
        super.init(fill: NSColor(white: 1, alpha: 0.08), radius: 4, border: false)
        let label = Text.label(title, size: 10, weight: .semibold, color: Theme.secondaryText)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 3),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -3)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }
}

extension Host {
    var fullGuideURL: URL? { Bundle.main.url(forResource: "Controller Guide", withExtension: "md") }

    @objc func showGuide() {
        if let guideWindow { guideWindow.makeKeyAndOrderFront(nil); return }
        func step(_ number: Int, _ text: String) -> NSView {
            let index = Text.label("\(number)", size: 12, weight: .semibold, color: Theme.accent)
            index.widthAnchor.constraint(equalToConstant: 14).isActive = true
            let body = Text.caption(text)
            body.textColor = Theme.primaryText
            body.font = .systemFont(ofSize: 13)
            body.preferredMaxLayoutWidth = 500
            let row = Controls.hstack([index, body], spacing: 10)
            row.alignment = .firstBaseline
            return row
        }
        let start = Card("Get Started", rows: [
            step(1, "In Live, choose MK3Live as a Control Surface. The Live light turns green when it connects."),
            step(2, "Arm a MIDI track with an instrument and select MK3 Performance as its input."),
            step(3, "Connect your MK3. Input and displays start automatically. Allow Input Monitoring if macOS asks.")
        ])

        let rows: [[NSView]] = PageGuide.pages.map { page in
            let name = Text.label(page.name, size: 13, weight: .semibold)
            let summary = Text.caption(page.summary)
            summary.preferredMaxLayoutWidth = 400
            let title = NSStackView(views: [name, KeyBadge(page.button)])
            title.orientation = .vertical
            title.alignment = .leading
            title.spacing = 5
            return [title, summary]
        }
        let grid = NSGridView(views: rows)
        grid.rowSpacing = 16
        grid.columnSpacing = 14
        grid.rowAlignment = .firstBaseline
        grid.column(at: 0).width = 92
        let pages = Card("Pages", rows: [grid])

        let hint = Text.caption("Press a page button on the MK3 or choose a page at the top of the window.")
        var footer: [NSView] = [hint]
        if fullGuideURL != nil {
            footer.append(Controls.push("Open Full Guide", target: self, action: #selector(openFullGuide)))
        }
        let column = Controls.column([start, pages, Controls.row(footer[0], Array(footer.dropFirst()))], spacing: 12,
                                     insets: NSEdgeInsets(top: 8, left: 16, bottom: 16, right: 16))
        column.widthAnchor.constraint(equalToConstant: 600).isActive = true
        let window = Host.makeWindow(title: "Maschine Live Guide", content: column, utility: true)
        window.makeKeyAndOrderFront(nil)
        guideWindow = window
    }

    @objc func openFullGuide() {
        if let url = fullGuideURL { NSWorkspace.shared.open(url) }
    }
}
