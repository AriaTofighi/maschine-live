import AppKit

enum PageGuide {
    struct Page {
        let name: String
        let button: String
        let summary: String
    }

    static let pages = [
        Page(name: "Drum", button: "PAD MODE",
             summary: "Play the armed Drum Rack. Hold MUTE, SOLO, SELECT or ERASE + pad to control individual drums."),
        Page(name: "Mixer", button: "MIXER",
             summary: "Eight vertical channel strips with live peak meters, faders, pan and sends. D1–D8 select or toggle Mute, Solo and Arm."),
        Page(name: "Device", button: "PLUG-IN",
             summary: "Curated Ableton Push banks and 6-page Pigments mapping. D1–D8 jump directly to parameter banks; Push 4D to enter Racks."),
        Page(name: "Channel", button: "CHANNEL",
             summary: "Dedicated selected-track strip: Volume, Pan, Sends A–D, Cue and Master on Knobs 1–8 with quick Mute/Solo/Arm."),
        Page(name: "Session", button: "SCENE",
             summary: "Launch clips from a 4 × 4 block of the Session view. D1–D4 launch scenes, D5–D8 stop tracks, ERASE + pad deletes clips."),
        Page(name: "Keys", button: "KEYBOARD",
             summary: "Play melodies in Live’s key and scale. Stays active on pads while you tweak PLUG-IN or MIXER up top."),
        Page(name: "Chords", button: "CHORDS",
             summary: "Play diatonic triads, 7ths, 9ths and sus chords locked to Live’s scale. Slide the Touch Strip in NOTES mode to strum."),
        Page(name: "Step", button: "STEP",
             summary: "Program notes with per-step velocity bars and live playhead. Knobs 1–4 edit velocity, length, probability and swing."),
        Page(name: "Browser", button: "BROWSER",
             summary: "Browse Live Places or all Arturia Pigments NKS presets by Type/Character/Bank with instant audio previews and 1-press loading.")
    ]

    static func summary(for mode: String) -> String? {
        pages.first { $0.name == mode }?.summary
    }
}

/// A small label styled like a hardware button legend.
final class KeyBadge: Surface {
    init(_ title: String) {
        super.init(fill: NSColor(white: 1, alpha: 0.08), radius: 4, border: false)
        let label = Text.label(title.capitalized, size: 11, weight: .medium, color: Theme.secondaryText)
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
        let start = Card("Get started", rows: [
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

        var views: [NSView] = [start, pages]
        if fullGuideURL != nil {
            views.append(Controls.row(NSView(), [Controls.push("Open Full Guide", target: self, action: #selector(openFullGuide))]))
        }
        let column = Controls.column(views, spacing: 12,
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
