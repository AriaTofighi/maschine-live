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
        /// SHIFT text for a page that differs from `shift`; an empty string means SHIFT does nothing there.
        let shiftOn: [String: String]

        init(_ name: String, _ controls: [HardwareControl], _ action: [String: String], shift: String? = nil,
             shiftOn: [String: String] = [:]) {
            self.name = name
            self.controls = controls
            self.action = action
            self.shift = shift
            self.shiftOn = shiftOn
        }

        func shiftText(on page: String) -> String? {
            if let text = shiftOn[page] { return text.isEmpty ? nil : text }
            return shift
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
                  .merging(["Arrange": "1–4: loop and playhead · 5–6: zoom and scroll · 7–8: track volume and sound/pan", "Mixer": "Track volume, pan or send", "Device": "Edit the device",
                            "Channel": "Edit the selected track",
                            "Step": "Velocity, length, chance and swing of the step",
                            "Browser": "Pigments: type, character, bank, preset",
                            "Pigments": "Edit the section’s 8 knobs · hold ERASE + touch: back to the preset",
                            "Synth": "Edit the section’s 8 knobs · hold ERASE + touch: back to the loaded value"]) { $1 },
              shift: "Fine adjustment"),
        Entry("FIXED VEL", [.button(.fixedVel)], ["*": "Toggle fixed velocity · Hold + encoder to set value"], shiftOn: ["Drum": "16 Velocities"]),
        Entry("SETTINGS", [.button(.settings)], ["*": "Hold + K1 sensitivity · K2 scaling"], shift: "Pad Settings"),
        Entry("◀ ▶", [.button(.arrowLeft), .button(.arrowRight)],
              ["Arrange": "Scroll half a screen", "Drum": "Drum Rack bank", "Keys": "Octave", "Chords": "Octave", "Mixer": "Previous or next 8 tracks",
               "Device": "Parameter bank", "Channel": "Previous or next track", "Session": "Move 4 tracks",
               "Step": "Step page", "Browser": "Up a folder or open it · Pigments: 8 presets",
               "Pigments": "Previous or next section", "Synth": "Previous or next section"],
              shift: "Drum, Keys, Chords: previous or next knob bank",
              shiftOn: ["Pigments": "Previous or next group", "Synth": "Previous or next group", "Arrange": "Previous or next locator"]),
        Entry("Encoder", [.encoder, .button(.navLeft), .button(.navRight), .button(.navUp), .button(.navDown)],
              ["Arrange": "Turn: scroll · Left/right: select clip · Shift + left/right: move by bar · Up/down: select track · Shift + up/down: move track", "Keys": "Turn: root note · Up/down: scale", "Chords": "Turn: root note · Up/down: scale",
               "Mixer": "Turn: Volume, Pan, Send · Up/down: send", "Device": "Turn: device · Up/down: bank",
               "Channel": "Select track", "Session": "Move the 4 × 4 block", "Step": "Step page",
               "Browser": "Scroll the list", "Drum": "Turn: pick the pad the knobs edit",
               "Pigments": "Structure menu (D8) open: turn to choose",
               "Synth": "Structure menu open: turn to choose (wavetables play as you turn) · left: back",
               "*": "Volume, swing or tempo when latched"]),
        Entry("Encoder push", [.button(.navPush)],
              ["Arrange": "Toggle follow", "Device": "Enter the Rack", "Mixer": "Show returns", "Browser": "Open the folder or load",
               "Pigments": "Structure menu open: stage the choice", "Synth": "Open the Structure menu · push again: keep the choice",
               "*": "—"],
              shift: "Device: leave the Rack", shiftOn: ["Pigments": "", "Synth": "Enter or leave the Rack", "Arrange": "Fit loop to selected clip"]),
        Entry("Pads", (0..<16).map { .pad($0) },
              ["Drum": "Play the Drum Rack", "Keys": "Play notes in the shared key (synced with Live’s scale by default)", "Chords": "Play chords",
               "Session": "Launch clips", "Patterns": "Select a Session clip", "Sections": "Jump to a locator", "Step": "Add or select steps", "*": "Keep playing the last pad mode",
               "Pigments": "Hold SAMPLING: pads are mod sources · tap routes the knob you touched · ERASE + pad removes it",
               "Synth": "Wavetable, Drift: hold SAMPLING, touch a knob, tap a source pad · ERASE + pad removes it"],
              shift: "1–4 Undo/Redo · 5–8 Quant/Nudge · 9–12 Clear/Copy/Paste · 13–16 Semi/Oct",
              shiftOn: ["Pigments": "With SAMPLING held: the second page of sources"]),
        Entry("D1 – D7", [.d1, .d2, .d3, .d4, .d5, .d6, .d7].map { HardwareControl.button($0) },
              ["Pigments": "Sub-pages of the section", "Synth": "Pages of the section"]),
        Entry("D8", [.button(.d8)], ["Pigments": "Structure menu · then Apply the staged edits, or Make editable",
                                     "Synth": "Structure menu: waves, filter types, voices, routing"],
              shiftOn: ["Pigments": "Discard the staged edits"]),
        Entry("SAMPLING", [.button(.sampling)], ["*": "Audio recording, conversion and slicing", "Pigments": "Hold: mod assign. Touch a knob, tap a pad, turn the knob for the amount",
                                                 "Synth": "Hold: mod assign (Wavetable, Drift). Turn the touched knob for the amount"]),
        Entry("FILE", [.button(.fileSave)], ["Pigments": "With SHIFT: save the patch to your User Library",
                                             "Synth": "With SHIFT: save an MK3 patch (SHIFT + PLUG-IN loads it)"]),

        Entry("Buttons 5 · 6", [], ["Browser": "Pigments: preview, auto-preview"],
              shift: "Star the preset · show favorites, recent, all"),
        Entry("PLAY", [.button(.play)], ["*": "Start playback"]),
        Entry("REC", [.button(.rec)],
              ["Session": "Hold + empty pad to record a clip", "Patterns": "Record in Session",
               "*": "Record where the pads play. Again: finish, or overdub"], shift: "Capture MIDI",
              shiftOn: ["Session": "Toggle Arrangement Record", "Patterns": "Toggle Arrangement Record"]),
        Entry("STOP", [.button(.stop)], ["*": "Stop playback · again: rewind to loop start / bar 1"]),
        Entry("RESTART", [.button(.restart)], ["*": "Play from the start"], shift: "Loop on or off"),
        Entry("PATTERN", [.button(.pattern)], ["*": "New clip · ⇧ Pin record length"]),
        Entry("EVENTS", [.button(.events)], ["*": "Edit clip · ⇧ Pin grid and strength"]),
        Entry("DUPLICATE", [.button(.duplicate)], ["*": "Double the clip · Hold + group: duplicate track"], shift: "Arrangement: copy whole loop section"),
        Entry("ERASE", [.button(.erase)],
              ["Session": "Hold + pad: delete the clip",
               "Step": "Hold + pad: delete the step",
               "Device": "Hold + PLUG-IN: delete the device",
               "Pigments": "Hold + knob touch: back to the preset · hold SAMPLING + pad: remove the route",
               "Synth": "Hold + knob touch: back to the loaded value · hold SAMPLING + pad: remove the route",
               "*": "Hold + REC or DUPLICATE: delete active clip · Hold + group A–H: delete that track"],
              shift: "Delete the selected track"),
        Entry("TAP", [.button(.tap)], ["*": "Tap tempo"], shift: "Metronome on or off"),
        Entry("FOLLOW", [.button(.follow)], ["*": "Follow on or off"]),
        Entry("SELECT", [.button(.select)],
              ["Step": "Hold + pad: choose the step pitch",
               "*": "Hold + group: select without arming"]),
        Entry("MUTE · SOLO", [.button(.mute), .button(.solo)],
              ["Arrange": "Tap: track · Shift + Mute: clip on/off", "*": "Tap: mute or solo the track · Hold + group: that track"]),
        Entry("GROUP A–H", [.g1, .g2, .g3, .g4, .g5, .g6, .g7, .g8].map { HardwareControl.button($0) },
              ["*": "Select track 1–8 and arm it · Hold ERASE + group: delete that track"], shift: "A / B: previous or next 8 · C–H: arm"),
        Entry("NOTE REPEAT", [.button(.noteRepeat)], ["*": "Hold and play pads to repeat. D1–D8: rate"], shift: "Latch"),
        Entry("VOLUME · SWING · TEMPO", [.button(.volume), .button(.swing), .button(.tempo)],
              ["*": "Encoder sets it. Press again to release"]),
        Entry("MACRO", [.button(.macroSet)], ["*": "Next Rack macro variation", "Pigments": "Recall snapshot A or B · knob 8 blends",
                                              "Synth": "Recall snapshot A or B · knob 8 blends"],
              shift: "Store a variation", shiftOn: ["Pigments": "Store snapshot A, then B", "Synth": "Store snapshot A, then B"]),
        Entry("VARIATION", [.button(.variation)], ["*": "Randomize the Rack’s macros", "Pigments": "Randomize this section",
                                                   "Synth": "Vary this section · Live’s Undo takes it back"]),
        Entry("LOCK", [.button(.lock)], ["*": "Keep the Device page on this device"], shift: "Mixer snapshots and morph"),
        Entry("AUTO", [.button(.auto)], ["*": "Tap to arm · Hold + turn while recording to write"], shift: "Automation editor"),
        Entry("ARRANGER", [.button(.arranger)], ["*": "Open Arrangement · again: Sections"], shift: "Switch Session / Arrangement"),
        Entry("PITCH · MOD · PERFORM · NOTES", [.button(.pitch), .button(.mod), .button(.performFX), .button(.notes)],
              ["*": "Touch strip: pitch bend, mod wheel, last touched knob, notes"]),
        Entry("PAD MODE · KEYBOARD · CHORDS · STEP", [.button(.padMode), .button(.keyboard), .button(.chords), .button(.step)],
              ["*": "Pads: Drum, Keys, Chords or Step"]),
        Entry("MIXER · PLUG-IN · CHANNEL", [.button(.mixer), .button(.plugin), .button(.channelMidi)],
              ["Device": "PLUG-IN again: device on or off", "*": "Screens: Mixer, Device or Channel"],
              shift: "CHANNEL: new playable MIDI track · PLUG-IN: New synth (Wavetable, Drift, … or a saved patch)"),
        Entry("SCENE · BROWSER", [.button(.scene), .button(.browser)],
              ["Browser": "BROWSER again: Pigments presets", "*": "Session · again: Patterns / Browser"]),
    ]

    /// What changes while Live shows Arrangement View: the loop brace is the pattern.
    static let arrangement: [String: String] = [
        "REC": "Arrangement Record on or off · PLAY starts the take · Hold ERASE: retry take",
        "PATTERN": "New clip · ⇧ Pin loop controls · D1–D8 loop length, punch, layer · Knobs 1–4 move the loop (⇧ by beats) · encoder slides it · ◀ ▶ section · push: fit clip",
        "DUPLICATE": "Copy clip after itself · Hold + group: dup track · ⇧ copy section",
        "RESTART": "Play from the loop start",
        "AUTO": "Re-enable overridden automation · else automation arm",
        "SCENE · BROWSER": "Session clips or browser · ⇧ SCENE: stamp scene to Arrangement",
    ]

    /// The hold-SHIFT legend: each control with its SHIFT action first (⇧) when there is one. Up to 22 lines.
    static func legend(page: String, arranger: Bool = false) -> [LegendLine] {
        let lines = entries.compactMap { entry -> LegendLine? in
            guard let base = entry.text(on: page), base != "—" else { return nil }
            let text = arranger && page != "Session" ? arrangement[entry.name] ?? base : base
            return LegendLine(entry.name, entry.shiftText(on: page).map { "⇧ " + $0 + " · " + text } ?? text)
        }
        guard page == "Pigments" || page == "Synth" else { return Array(lines.prefix(22)) }
        // The editor's own controls lead; the generic ones follow until the 22 lines run out.
        let lead = ["Knobs", "◀ ▶", "Encoder", "Encoder push", "D1 – D7", "D8", "SAMPLING", "FILE", "MACRO", "VARIATION", "ERASE", "Pads"]
        let rank = { (line: LegendLine) in lead.firstIndex(of: line.button) ?? lead.count }
        return Array(lines.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.map(\.element).prefix(22))
    }

    /// Faceplate tooltip for a control on this page, or nil for D1–D8 and unlisted controls.
    static func tooltip(for control: HardwareControl, page: String, arranger: Bool = false) -> String? {
        guard let entry = entries.first(where: { $0.controls.contains(control) }),
              let base = entry.text(on: page), base != "—" else { return nil }
        let text = arranger && page != "Session" ? arrangement[entry.name] ?? base : base
        if case let .pad(hid) = control, let shortcut = PadShortcut.forHIDPad(hid) {
            return text + "\nSHIFT: " + shortcut.title
        }
        return entry.shiftText(on: page).map { text + "\nSHIFT: " + $0 } ?? text
    }
}
