import MK3Kit
import PanelKit
import PadKit

/// What every fixed hardware control does in Ableton, per page. One table feeds the hold-SHIFT legend on
/// the MK3 screens, the faceplate tooltips and the in-app guide, so they can't drift apart.
/// D1–D8 aren't listed: their labels come from Live with each page.
enum ButtonGuide {
    struct Entry {
        let name: String
        let controls: [HardwareControl]
        /// What it does, by page. "*" applies to pages without their own text.
        let action: [String: String]
        let shift: String?

        init(_ name: String, _ controls: [HardwareControl], _ action: [String: String], shift: String? = nil) {
            self.name = name
            self.controls = controls
            self.action = action
            self.shift = shift
        }

        func text(on page: String) -> String? { action[page] ?? action["*"] }
    }

    static let padPages = ["Drum", "Keys", "Chords"]

    private static func on(_ pages: [String], _ text: String) -> [String: String] {
        Dictionary(uniqueKeysWithValues: pages.map { ($0, text) })
    }

    static let entries: [Entry] = [
        // Page-specific controls first: they lead the legend.
        Entry("Knobs", (0..<8).map { .knob($0) },
              on(padPages, "Edit the sound the pads play. Touch to see them")
                  .merging(["Arrange": "Loop position, start, end, playhead, zoom and scroll", "Mixer": "Track volume, pan or send", "Device": "Edit the device",
                            "Channel": "Edit the selected track",
                            "Step": "Velocity, length, chance and swing of the step",
                            "Browser": "Pigments: type, character, bank, preset"]) { $1 },
              shift: "Fine adjustment"),
        Entry("◀ ▶", [.button(.arrowLeft), .button(.arrowRight)],
              ["Arrange": "Scroll half a screen", "Drum": "Drum Rack bank", "Keys": "Octave", "Chords": "Octave", "Mixer": "Previous or next 8 tracks",
               "Device": "Parameter bank", "Channel": "Previous or next track", "Session": "Move 4 tracks",
               "Step": "Step page", "Browser": "Up a folder or open it · Pigments: 8 presets"],
              shift: "Drum, Keys, Chords: previous or next knob bank"),
        Entry("Encoder", [.encoder, .button(.navLeft), .button(.navRight), .button(.navUp), .button(.navDown)],
              ["Arrange": "Scroll bars or select track", "Keys": "Turn: root note · Up/down: scale", "Chords": "Turn: root note · Up/down: scale",
               "Mixer": "Turn: Volume, Pan, Send · Up/down: send", "Device": "Turn: device · Up/down: bank",
               "Channel": "Select track", "Session": "Move the 4 × 4 block", "Step": "Step page",
               "Browser": "Scroll the list", "Drum": "Volume, swing or tempo when latched",
               "*": "Volume, swing or tempo when latched"]),
        Entry("Encoder push", [.button(.navPush)],
              ["Arrange": "Toggle follow", "Device": "Enter the Rack", "Mixer": "Show returns", "Browser": "Open the folder or load",
               "*": "—"], shift: "Device: leave the Rack"),
        Entry("Pads", (0..<16).map { .pad($0) },
              ["Drum": "Play the Drum Rack", "Keys": "Play notes in the shared key (synced with Live’s scale by default)", "Chords": "Play chords",
               "Session": "Launch clips", "Step": "Add or select steps", "*": "Keep playing the last pad mode"],
              shift: "1–4 Undo/Redo · 5–8 Quant/Nudge · 9–12 Clear/Copy/Paste · 13–16 Semi/Oct"),

        Entry("Buttons 5 · 6", [], ["Browser": "Pigments: preview, auto-preview"],
              shift: "Star the preset · show favorites, recent, all"),
        Entry("PLAY", [.button(.play)], ["*": "Start playback"]),
        Entry("REC", [.button(.rec)],
              ["Session": "Hold + empty pad: record into that slot",
               "*": "Record where the pads play. Again: finish, or overdub"], shift: "Capture MIDI"),
        Entry("STOP", [.button(.stop)], ["*": "Stop playback · again: rewind to loop start / bar 1"]),
        Entry("RESTART", [.button(.restart)], ["*": "Play from the start"], shift: "Loop on or off"),
        Entry("PATTERN", [.button(.pattern)], ["*": "Tap: new clip · Hold: record length"]),
        Entry("EVENTS", [.button(.events)], ["*": "Tap: quantize · Hold: grid and strength"], shift: "Quantize 50%"),
        Entry("DUPLICATE", [.button(.duplicate)], ["*": "Double the clip"], shift: "Arrangement: copy whole loop section"),
        Entry("ERASE", [.button(.erase)],
              ["Session": "Hold + pad: delete the clip",
               "Step": "Hold + pad: delete the step",
               "Device": "Hold + PLUG-IN: delete the device",
               "*": "Hold + REC or DUPLICATE: delete active clip"]),
        Entry("TAP", [.button(.tap)], ["*": "Tap tempo"], shift: "Metronome on or off"),
        Entry("FOLLOW", [.button(.follow)], ["*": "Follow on or off"]),
        Entry("SELECT", [.button(.select)],
              ["Step": "Hold + pad: choose the step pitch",
               "*": "Hold + group: select without arming"]),
        Entry("MUTE · SOLO", [.button(.mute), .button(.solo)],
              ["*": "Tap: mute or solo the track · Hold + group: that track"]),
        Entry("GROUP A–H", [.g1, .g2, .g3, .g4, .g5, .g6, .g7, .g8].map { HardwareControl.button($0) },
              ["*": "Select track 1–8 and arm it"], shift: "A / B: previous or next 8 · C–H: arm"),
        Entry("NOTE REPEAT", [.button(.noteRepeat)], ["*": "Hold and play pads to repeat. D1–D8: rate"], shift: "Latch"),
        Entry("VOLUME · SWING · TEMPO", [.button(.volume), .button(.swing), .button(.tempo)],
              ["*": "Encoder sets it. Press again to release"]),
        Entry("MACRO", [.button(.macroSet)], ["*": "Next Rack macro variation"], shift: "Store a variation"),
        Entry("VARIATION", [.button(.variation)], ["*": "Randomize the Rack’s macros"]),
        Entry("LOCK", [.button(.lock)], ["*": "Keep the Device page on this device"]),
        Entry("AUTO", [.button(.auto)], ["*": "Automation arm"]),
        Entry("ARRANGER", [.button(.arranger)], ["*": "Open Arrangement"], shift: "Switch Live’s desktop view"),
        Entry("PITCH · MOD · PERFORM · NOTES", [.button(.pitch), .button(.mod), .button(.performFX), .button(.notes)],
              ["*": "Touch strip: pitch bend, mod wheel, last touched knob, notes"]),
        Entry("FIXED VEL", [.button(.fixedVel)], ["*": "Constant velocity 100"]),
        Entry("PAD MODE · KEYBOARD · CHORDS · STEP", [.button(.padMode), .button(.keyboard), .button(.chords), .button(.step)],
              ["*": "Pads: Drum, Keys, Chords or Step"]),
        Entry("MIXER · PLUG-IN · CHANNEL", [.button(.mixer), .button(.plugin), .button(.channelMidi)],
              ["Device": "PLUG-IN again: device on or off", "*": "Screens: Mixer, Device or Channel"],
              shift: "CHANNEL: new playable MIDI track"),
        Entry("SCENE · BROWSER", [.button(.scene), .button(.browser)],
              ["Browser": "BROWSER again: Pigments presets", "*": "Session clips or the browser"]),
    ]

    /// What changes while Live shows Arrangement View: the loop brace is the pattern.
    static let arrangement: [String: String] = [
        "REC": "Record (loops if Loop is on). Again: stop",
        "PATTERN": "Hold: loop brace, Knobs 1–4, ◀ ▶ sections",
        "EVENTS": "Tap: quantize the clip · Hold: grid and strength",
        "DUPLICATE": "Copy clip after itself · ⇧ copy whole loop section",
        "RESTART": "Play from the loop start",
    ]

    /// The hold-SHIFT legend: each control with its SHIFT action first (⇧) when there is one. Up to 22 lines.
    static func legend(page: String, arranger: Bool = false) -> [LegendLine] {
        let lines = entries.compactMap { entry -> LegendLine? in
            guard let base = entry.text(on: page), base != "—" else { return nil }
            let text = arranger && page != "Session" ? arrangement[entry.name] ?? base : base
            return LegendLine(entry.name, entry.shift.map { "⇧ " + $0 + " · " + text } ?? text)
        }
        return Array(lines.prefix(22))
    }

    /// Faceplate tooltip for a control on this page, or nil for D1–D8 and unlisted controls.
    static func tooltip(for control: HardwareControl, page: String, arranger: Bool = false) -> String? {
        guard let entry = entries.first(where: { $0.controls.contains(control) }),
              let base = entry.text(on: page), base != "—" else { return nil }
        let text = arranger && page != "Session" ? arrangement[entry.name] ?? base : base
        if case let .pad(hid) = control, let shortcut = PadShortcut.forHIDPad(hid) {
            return text + "\nSHIFT: " + shortcut.title
        }
        return entry.shift.map { text + "\nSHIFT: " + $0 } ?? text
    }
}
