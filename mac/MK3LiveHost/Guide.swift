import AppKit
import PadKit

enum PageGuide {
    struct Page {
        let name: String
        let button: String
        let summary: String
    }

    static let pages = [
        Page(name: "Drum", button: "PAD MODE",
             summary: "Play the Drum Rack the pads play. D1–D4 undo, redo, capture and quantize, D5 switches the knobs between kit and pad, D6 switches between the MIDI clip and pad details, D8 makes the selected track playable. Knobs edit the hit pad’s sound."),
        Page(name: "Mixer", button: "MIXER",
             summary: "Eight channel strips with meters and faders. D1–D4 switch between Volume, Pan, Sends and Returns. Group A–H select tracks."),
        Page(name: "Device", button: "PLUG-IN",
             summary: "Curated Ableton Push banks and 8-bank Pigments mapping. D1–D8 jump directly to parameter banks; push the encoder to enter Racks. PLUG-IN again turns the device on or off."),
        Page(name: "Channel", button: "CHANNEL",
             summary: "Dedicated selected-track strip: Volume, Pan, Sends A–D, Cue and Master on Knobs 1–8 with quick Mute/Solo/Arm."),
        Page(name: "Arrange", button: "ARRANGER",
             summary: "View the timeline alongside the active MIDI or audio clip. D1 fits the loop to the clip, D2–D4 jump and set locators, D5 widens the timeline, D6 cycles 4/6/8 tracks, D7 toggles Loop, and D8 snaps to Playhead or returns from Session override. Touch Knobs 1–8 for a live HUD."),
        Page(name: "Session", button: "SCENE",
             summary: "Launch clips from a 4 × 4 block of the Session view. D1–D4 launch scenes, D5–D8 stop tracks, ERASE + pad deletes clips."),
        Page(name: "Keys", button: "KEYBOARD",
             summary: "Play melodies in one key shared with Chords. Sync Live (on by default) links it to the Set’s key; Chromatic turns Live’s Scale mode off. Knobs edit the instrument. Stays active on pads while you tweak PLUG-IN or MIXER up top."),
        Page(name: "Chords", button: "CHORDS",
             summary: "Play diatonic triads, 7ths, 9ths and sus chords in the shared key. Slide the Touch Strip in NOTES mode to strum."),
        Page(name: "Step", button: "STEP",
             summary: "Program notes step by step. Knobs 1–4 edit velocity, length, chance and swing."),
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

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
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
            step(2, "Select a MIDI track with an instrument and press Make playable (Drum D8). It sets the input to MK3 Performance and arms it."),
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

        let buttonRows: [[NSView]] = ButtonGuide.entries.compactMap { entry in
            guard let text = entry.text(on: "*"), text != "—" else { return nil }
            let name = Text.label(entry.name, size: 12, weight: .semibold)
            name.preferredMaxLayoutWidth = 150
            let body = Text.caption(entry.shift.map { text + "\nSHIFT: " + $0 } ?? text)
            body.preferredMaxLayoutWidth = 380
            return [name, body]
        }
        let buttonGrid = NSGridView(views: buttonRows)
        buttonGrid.rowSpacing = 8
        buttonGrid.columnSpacing = 14
        buttonGrid.rowAlignment = .firstBaseline
        buttonGrid.column(at: 0).width = 160
        let buttons = Card("Buttons · hold SHIFT on the MK3 to see them per page", rows: [buttonGrid])

        let padRows = (0..<4).map { row in
            (0..<4).map { column -> NSView in
                let shortcut = PadShortcut.allCases[(3-row)*4+column]
                return Text.caption("\(shortcut.rawValue + 1)  " + shortcut.title)
            }
        }
        let shortcutGrid = NSGridView(views: padRows)
        shortcutGrid.rowSpacing = 8
        shortcutGrid.columnSpacing = 14
        var views: [NSView] = [start, pages, buttons, Card("Pad SHIFT Shortcuts", rows: [shortcutGrid])]
        if fullGuideURL != nil {
            views.append(Controls.row(NSView(), [Controls.push("Open Full Guide", target: self, action: #selector(openFullGuide))]))
        }
        let column = Controls.column(views, spacing: 12,
                                     insets: NSEdgeInsets(top: 8, left: 16, bottom: 16, right: 16))
        column.translatesAutoresizingMaskIntoConstraints = false
        column.widthAnchor.constraint(equalToConstant: 600).isActive = true
        let document = FlippedView()
        document.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(column)
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: document.topAnchor),
            column.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            column.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            column.bottomAnchor.constraint(equalTo: document.bottomAnchor)
        ])
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.documentView = document
        scroll.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            scroll.widthAnchor.constraint(equalToConstant: 600),
            scroll.heightAnchor.constraint(equalToConstant: 720)
        ])
        let window = Host.makeWindow(title: "Maschine Live Guide", content: scroll, utility: true)
        window.makeKeyAndOrderFront(nil)
        guideWindow = window
    }

    @objc func openFullGuide() {
        if let url = fullGuideURL { NSWorkspace.shared.open(url) }
    }
}
