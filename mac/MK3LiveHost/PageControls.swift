import AppKit
import MK3Kit
import PanelKit
import PadKit

final class PageControls: NSObject {
    enum MasterEncoderMode: String {
        case nav = ""
        case volume = "Volume"
        case swing = "Swing"
        case tempo = "Tempo"
    }

    enum StripMode: String {
        case pitch = "Pitch"
        case mod = "Mod"
        case perform = "Perform"
        case notes = "Notes"
    }

    unowned let host: Host
    private(set) var page: ControlPage? { didSet { updatePadRouting() } }
    private let waveforms = WaveformCache()
    private var requestedFile: String?
    private(set) var waveform: Waveform?

    func selectWaveformFile(_ path: String?) {
        guard path != requestedFile else { return }
        requestedFile = path
        waveform = nil
        waveforms.load(path) { [weak self] waveform in
            guard let self, self.requestedFile == path else { return }
            self.waveform = waveform
            self.host.updateLiveFaces()
        }
    }

    let modes = ShortcutProfile.modes
    lazy var chooser: NSSegmentedControl = {
        let control = NSSegmentedControl(labels: modes, trackingMode: .selectOne, target: self, action: #selector(choose))
        control.segmentDistribution = .fillEqually
        control.selectedSegment = 0
        for (index, mode) in modes.enumerated() { control.setToolTip(PageGuide.summary(for: mode), forSegment: index) }
        control.setAccessibilityLabel("Controller page")
        return control
    }()

    private var mappings = ShortcutProfile.factory
    private let mappingURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MK3Live/mappings.json")
    private let mappingStatus = Text.label("", size: 11.5, color: Theme.secondaryText)

    private func loadMappings(restore: Bool = false) {
        do {
            if restore || !FileManager.default.fileExists(atPath: mappingURL.path) {
                try ShortcutProfile.restore(mappingURL)
            }
            mappings = try ShortcutProfile.read(mappingURL)
            mappingStatus.stringValue = mappings.bindings.count == 1 ? "1 shortcut loaded" : "\(mappings.bindings.count) shortcuts loaded"
        } catch { mappingStatus.stringValue = error.localizedDescription }
        mappingStatus.toolTip = mappingStatus.stringValue
    }

    @objc func reloadMappings() { loadMappings(); reportMappings() }
    @objc func restoreMappings() { loadMappings(restore: true); reportMappings() }

    private func reportMappings() {
        guard !mappingStatus.stringValue.hasSuffix("loaded") else { return }
        let alert = NSAlert()
        alert.messageText = "Couldn’t load shortcuts"
        alert.informativeText = mappingStatus.stringValue
        alert.runModal()
    }

    private func mapped(_ control: String) -> Bool {
        // Don't intercept Group A-H when a track modifier (MUTE/SOLO/SELECT) is held!
        if (muteHeld || soloHeld || selectHeld) && control.hasPrefix("g") { return false }
        guard let b = mappings.match(control, mode: page?.mode ?? "Drum", shift: host.shiftHeld) else { return false }
        // If factory g1 -> edit.drums("Drums") has no track named "Drums", fall through to Track 1 direct select.
        if b.action == "edit.drums", let target = b.track, !host.tracks.isEmpty,
           !host.tracks.contains(where: { $0.name == target }) {
            return false
        }
        if b.action.hasPrefix("page.") { select(String(b.action.dropFirst(5))) }
        else {
            if b.action == "edit.drums" { host.panicNotes(); host.endTouch(); cancelTouches() }
            host.bridge?.command(b.action, session: host.session, fields: b.track.map { ["track": $0] } ?? [:])
        }
        return true
    }

    private var tokens = [Int: String]()
    var clockOffset: Double?
    private var anchor: BeatAnchor?
    private var ledTimer: Timer?
    private(set) var playhead: Int?

    // Modifiers & decoupled modes
    var selectHeld = false
    var recordHeld = false
    var eraseHeld = false
    var swingHeld = false
    var muteHeld = false
    var soloHeld = false
    private var muteUsedAsChord = false
    private var soloUsedAsChord = false
    private(set) var masterMode: MasterEncoderMode = .nav
    private(set) var stripMode: StripMode = .pitch
    var pigmentsBrowserActive = false {
        didSet {
            if pigmentsBrowserActive {
                host.pigments.loadIfNeeded()
                host.pigments.schedulePreview()
            } else {
                host.pigments.stopPreview()
            }
            host.updateLiveFaces()
            host.updateLEDs()
        }
    }
    var autoArmOnSelect = true

    private(set) var controlPads = Set<Int>() { didSet { updatePadRouting() } }
    private(set) var touched = Set<Int>()
    private var blockedTouches = Set<Int>()
    private var remainder = Array(repeating: 0.0, count: 8)
    private var pendingMode: String? { didSet { updatePadRouting() } }

    private func updatePadRouting() {
        let drumModifierPad = (page?.mode == "Drum" || host.activePadMode == "Drum") && (muteHeld || soloHeld || selectHeld || eraseHeld)
        host.input.setControlPage(pendingMode != nil || !controlPads.isEmpty || page?.mode == "Step" || page?.mode == "Session" || drumModifierPad || host.noteRepeater.isEnabled)
    }

    private var lastHeartbeat = 0.0
    private var lastStrumPitch: UInt8?

    init(host: Host) { self.host = host }

    func prepare() { loadMappings() }

    private func showMode(_ mode: String) {
        chooser.selectedSegment = modes.firstIndex(of: mode) ?? 0
    }

    func reset() {
        selectWaveformFile(nil)
        pigmentsBrowserActive = false
        page = nil
        clockOffset = nil
        updateAnchor(nil)
        pendingMode = nil
        tokens.removeAll()
        blockedTouches = touched
        remainder = Array(repeating: 0, count: 8)
        masterMode = .nav
        showMode("Drum")
    }

    var waitingForMode: Bool { pendingMode != nil }

    func applyMeters(_ levels: [Int], generation: Int) -> Bool {
        page?.applyMeters(levels, generation: generation) == true
    }

    func receive(_ next: ControlPage) {
        if page?.generation != next.generation || page?.mode != next.mode {
            blockedTouches = touched
            tokens.removeAll()
            remainder = Array(repeating: 0, count: 8)
        }
        let modeChanged = page?.mode != next.mode
        page = next
        host.syncRepeatMode(page: next.mode)
        if modeChanged && next.mode != "Browser" && pigmentsBrowserActive {
            pigmentsBrowserActive = false
        }
        if !pigmentsBrowserActive {
            selectWaveformFile(next.mode == "Browser" ? next.localFile : nil)
        }
        updateAnchor(next.mode == "Step" ? next.clock : nil)
        if pendingMode == next.mode { pendingMode = nil }
        if pendingMode == nil { showMode(next.mode) }
    }

    private func updateAnchor(_ next: BeatAnchor?) {
        anchor = next
        if anchor?.running == true && ledTimer == nil {
            let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.advance() }
            RunLoop.main.add(timer, forMode: .common)
            ledTimer = timer
        } else if anchor?.running != true {
            ledTimer?.invalidate()
            ledTimer = nil
        }
        advance()
    }

    private func advance() {
        let step = clockOffset.flatMap { anchor?.hidPad(at: DispatchTime.now().uptimeNanoseconds, offset: $0) }
        if playhead != step { playhead = step; host.updateLEDs() }
    }

    @objc func choose() { select(modes.indices.contains(chooser.selectedSegment) ? modes[chooser.selectedSegment] : "Drum") }

    func select(_ mode: String) {
        guard host.session != nil, modes.contains(mode) else { reset(); return }
        host.input.setControlPage(true)
        if mode != page?.mode {
            // Only flush held performance notes if switching into a control-pad mode (Step/Session) or changing pad modes.
            if ["Session", "Step", "Drum", "Keys", "Chords"].contains(mode) { host.panicNotes() }
            recordHeld = false
        }
        if mode != "Browser" && pigmentsBrowserActive { pigmentsBrowserActive = false }
        host.endTouch()
        cancelTouches()
        pendingMode = mode
        host.bridge?.command("page.mode", session: host.session, fields: ["mode": mode])
    }

    func send(_ action: String, _ fields: [String: Any] = [:]) {
        guard let page, pendingMode == nil else { return }
        var command = fields
        command["generation"] = page.generation
        host.bridge?.command("page." + action, session: host.session, fields: command)
    }

    static let modeButtons: [MK3Button: String] = [
        .padMode: "Drum", .mixer: "Mixer", .plugin: "Device", .channelMidi: "Channel",
        .scene: "Session", .keyboard: "Keys", .chords: "Chords", .step: "Step", .browser: "Browser"
    ]

    func button(_ button: MK3Button, down: Bool) -> Bool {
        if down && mapped(button.identifier) { return true }
        defer {
            if [.select, .erase, .swing, .rec, .mute, .solo, .volume, .tempo, .noteRepeat,
                .pitch, .mod, .performFX, .notes].contains(button) {
                updatePadRouting()
                host.updateLEDs()
                host.updateLiveFaces()
            }
        }

        // Note Repeat button
        if button == .noteRepeat {
            host.noteRepeater.setHeld(down, shift: host.shiftHeld)
            return true
        }

        // While Note Repeat is on: D1–D4 pick the division, D5 toggles triplets,
        // D6–D8 pick the arp direction on Keys/Chords, D8 latches on Drum.
        if host.noteRepeater.isEnabled, let i = button.displayButtonIndex {
            if down {
                let repeater = host.noteRepeater
                switch i {
                case 0...3: repeater.setDivision(i)
                case 4: repeater.toggleTriplet()
                case 5...7 where repeater.isArp: repeater.setArpStyle(NoteRepeater.ArpStyle(rawValue: i - 5) ?? .up)
                case 7: repeater.toggleLatch(); updatePadRouting()
                default: break
                }
                host.updateLEDs()
                host.updateLiveFaces()
            }
            return true
        }

        // Touch Strip mode buttons
        if down {
            switch button {
            case .pitch: stripMode = .pitch; return true
            case .mod: stripMode = .mod; return true
            case .performFX: stripMode = .perform; return true
            case .notes: stripMode = .notes; return true
            default: break
            }
        }

        // Master 4D encoder latch buttons (VOLUME / SWING / TEMPO)
        if button == .volume {
            if down { masterMode = (masterMode == .volume) ? .nav : .volume }
            return true
        }
        if button == .tempo {
            if down { masterMode = (masterMode == .tempo) ? .nav : .tempo }
            return true
        }
        if button == .swing {
            swingHeld = down
            if down && page?.mode != "Step" {
                masterMode = (masterMode == .swing) ? .nav : .swing
            }
            return true
        }

        // Track / Pad Mute & Solo modifiers (tap alone toggles selected track; hold + Group/Pad targets that item!)
        if button == .mute {
            if down { muteHeld = true; muteUsedAsChord = false }
            else {
                muteHeld = false
                if !muteUsedAsChord { host.bridge?.command("track.mute", session: host.session, fields: [:]) }
            }
            return true
        }
        if button == .solo {
            if down { soloHeld = true; soloUsedAsChord = false }
            else {
                soloHeld = false
                if !soloUsedAsChord { host.bridge?.command("track.solo", session: host.session, fields: [:]) }
            }
            return true
        }
        if button == .select { selectHeld = down; return false }
        if button == .erase { eraseHeld = down; return false }

        // Group A–H: Direct Track Select (or Mute/Solo/Arm with modifier, or Shift+A-H bank)
        if let groupIdx = button.groupIndex {
            if down {
                if muteHeld {
                    muteUsedAsChord = true
                    host.bridge?.command("track.mute", session: host.session, fields: ["index": groupIdx])
                } else if soloHeld {
                    soloUsedAsChord = true
                    host.bridge?.command("track.solo", session: host.session, fields: ["index": groupIdx])
                } else if selectHeld {
                    host.bridge?.command("track.select", session: host.session, fields: ["index": groupIdx, "autoArm": false])
                } else if host.shiftHeld {
                    if groupIdx == 0 { host.bridge?.command("track.bank", session: host.session, fields: ["delta": -1]) }
                    else if groupIdx == 1 { host.bridge?.command("track.bank", session: host.session, fields: ["delta": 1]) }
                    else { host.bridge?.command("track.arm", session: host.session, fields: ["index": groupIdx]) }
                } else {
                    host.bridge?.command("track.select", session: host.session, fields: ["index": groupIdx, "autoArm": autoArmOnSelect])
                }
            }
            return true
        }

        // Global songwriting action buttons
        if down {
            switch button {
            case .auto:
                host.bridge?.command("transport.auto_arm", session: host.session, fields: [:])
                return true
            case .arranger:
                host.bridge?.command("view.toggle_arranger", session: host.session, fields: [:])
                return true
            case .lock:
                host.bridge?.command("device.lock", session: host.session, fields: [:])
                return true
            case .restart:
                host.bridge?.command(host.shiftHeld ? "transport.loop" : "transport.restart", session: host.session, fields: [:])
                return true
            case .follow:
                host.bridge?.command("view.follow", session: host.session, fields: [:])
                return true
            case .duplicate:
                host.bridge?.command("clip.duplicate", session: host.session, fields: [:])
                return true
            case .events:
                host.bridge?.command("clip.quantize", session: host.session, fields: ["amount": host.shiftHeld ? 0.5 : 1.0])
                return true
            case .pattern:
                host.bridge?.command("clip.create", session: host.session, fields: ["bars": host.shiftHeld ? 4 : 2])
                return true
            default: break
            }
        }

        // Context-smart REC button (Shift + REC = Capture MIDI!)
        if button == .rec {
            if page?.mode == "Session" {
                recordHeld = down
                return true
            }
            if down {
                if host.shiftHeld {
                    host.bridge?.command("transport.capture", session: host.session, fields: [:])
                } else if page?.mode == "Drum" && host.sessionRecord.isEnabled {
                    return false // let Host.recordSlot() handle Drum Rack slot recording
                } else {
                    host.bridge?.command("transport.record", session: host.session, fields: [:])
                }
            }
            return true
        }

        // Mode buttons (Top Screen Modes + Pad Modes)
        if let mode = Self.modeButtons[button] {
            if down {
                if button == .browser && page?.mode == "Browser" && host.pigments.isAvailable {
                    // Pressing BROWSER again toggles between Live Places and Pigments NKS browser!
                    pigmentsBrowserActive.toggle()
                    return true
                }
                masterMode = .nav
                select(mode)
            }
            return true
        }

        // Capacitive knob touches (tracks touched set for display focus highlight too!)
        if let i = button.knobTouchIndex {
            if down {
                touched.insert(i)
                if pendingMode != nil { blockedTouches.insert(i) }
            } else {
                touched.remove(i)
                blockedTouches.remove(i)
                remainder[i] = 0
                if let token = tokens.removeValue(forKey: i) { send("release", ["gesture": token, "index": i]) }
            }
            host.updateLiveFaces(continuous: true)
            guard let page, page.mode != "Drum" || pendingMode != nil else { return false }
            if down && pendingMode == nil && ["Mixer", "Device", "Channel"].contains(page.mode) {
                let token = UUID().uuidString
                tokens[i] = token
                send("touch", ["gesture": token, "index": i])
            }
            return true
        }

        // Pigments NKS Browser intercepts screen buttons & navigation when active
        if page?.mode == "Browser" && pigmentsBrowserActive {
            if let i = button.displayButtonIndex {
                if down { handlePigmentsSoft(i) }
                return true
            }
            switch button {
            case .arrowLeft: if down { host.pigments.step(-8) }; return true
            case .arrowRight: if down { host.pigments.step(8) }; return true
            case .navUp: if down { host.pigments.step(-1) }; return true
            case .navDown: if down { host.pigments.step(1) }; return true
            case .navLeft: if down { host.pigments.cycleType(-1) }; return true
            case .navRight: if down { host.pigments.cycleType(1) }; return true
            case .navPush: if down { host.loadCurrentPigmentsPreset() }; return true
            default: break
            }
        }

        // Drum page: D1–D4 are Undo, Redo, Capture and Quantize, as labelled on the left display.
        if (page == nil || page?.mode == "Drum") && pendingMode == nil, let i = button.displayButtonIndex {
            if down, i < 4 {
                let action = ["edit.undo", "edit.redo", "transport.capture", "clip.quantize"][i]
                host.bridge?.command(action, session: host.session, fields: action == "clip.quantize" ? ["amount": 1.0] : [:])
            }
            return true
        }

        guard let page, page.mode != "Drum" || pendingMode != nil else { return false }
        if let i = button.displayButtonIndex {
            if down {
                if page.mode == "Browser" && i == 1 && host.pigments.isAvailable {
                    pigmentsBrowserActive = true
                    return true
                }
                send("soft", ["index": i])
            }
            return true
        }
        switch button {
        case .arrowLeft, .arrowRight:
            if down { send("bank", ["delta": button == .arrowLeft ? -1 : 1]) }
        case .navLeft, .navRight, .navUp, .navDown:
            if down { send("axis", ["axis": [.navUp, .navDown].contains(button) ? "vertical" : "horizontal",
                                    "delta": [.navLeft, .navUp].contains(button) ? -1 : 1]) }
        case .navPush:
            if down { send("push", ["fine": host.shiftHeld]) }
        default: return false
        }
        return true
    }

    private func handlePigmentsSoft(_ index: Int) {
        switch index {
        case 0: pigmentsBrowserActive = false // Switch back to Live Places
        case 1: host.pigments.cycleType(host.shiftHeld ? -1 : 1)
        case 2: host.pigments.cycleCharacter(host.shiftHeld ? -1 : 1)
        case 3:
            if host.shiftHeld { host.pigments.clearFilters() }
            else { host.pigments.cycleBank(1) }
        case 4: host.pigments.schedulePreview(immediate: true)
        case 5: host.pigments.toggleAutoPreview()
        case 6: host.pigments.stopPreview(); host.pigments.status = "Preview stopped"; host.updateLiveFaces()
        case 7: host.loadCurrentPigmentsPreset()
        default: break
        }
    }

    func pad(_ index: Int, pressure: Int, hardware: Bool = false) -> Bool {
        let bank = host.bank

        // Note Repeat intercepts pads while held/latched on performance pages
        if host.noteRepeater.isEnabled && !["Session", "Step"].contains(page?.mode ?? "") {
            let down = pressure >= bank.pressThreshold(for: index)
            let up = pressure <= bank.releaseThreshold(for: index)
            let pitches: [UInt8]
            if let chords = bank.chords, chords.indices.contains(index), !chords[index].isEmpty {
                pitches = chords[index]
            } else {
                pitches = bank.notes[index] < 128 ? [bank.notes[index]] : []
            }
            let vel = host.velocityMode.velocity(peak: pressure, response: host.padResponse, pad: index)
            if up {
                controlPads.remove(index)
                host.noteRepeater.updatePad(index, pitches: pitches, velocity: vel, down: false)
                host.schedulePadFeedback()
                return true
            }
            if down || controlPads.contains(index) {
                controlPads.insert(index)
                host.noteRepeater.updatePad(index, pitches: pitches, velocity: vel, down: true)
                host.schedulePadFeedback()
                return true
            }
            return true
        }

        // Drum Pad quick Mute / Solo / Select / Erase modifiers!
        if (page?.mode == "Drum" || host.activePadMode == "Drum") && !["Session", "Step"].contains(page?.mode ?? "") &&
            (muteHeld || soloHeld || selectHeld || eraseHeld) {
            if pressure <= bank.releaseThreshold(for: index) && controlPads.remove(index) != nil {
                host.schedulePadFeedback()
                return true
            }
            if controlPads.contains(index) { return true }
            if pressure >= bank.pressThreshold(for: index) {
                controlPads.insert(index)
                let note = Int(bank.notes[index])
                if muteHeld { muteUsedAsChord = true; host.drumPadAction("drum.mute", note: note) }
                else if soloHeld { soloUsedAsChord = true; host.drumPadAction("drum.solo", note: note) }
                else if selectHeld { host.drumPadAction("drum.select", note: note) }
                else if eraseHeld { host.drumPadAction("drum.clear", note: note) }
                host.schedulePadFeedback()
            }
            return true
        }

        if pressure <= bank.releaseThreshold(for: index) && controlPads.remove(index) != nil {
            host.schedulePadFeedback()
            send("padUp", ["index": index])
            return true
        }
        if controlPads.contains(index) { return true }
        if host.shiftHeld && (index == 12 || index == 13) && !bank.isDown(index) {
            return false   // PadBank owns both edges of the Undo/Redo chord.
        }
        guard pendingMode != nil || ["Session", "Step"].contains(page?.mode ?? "") else { return false }
        if bank.isDown(index) {
            if pressure <= bank.releaseThreshold(for: index) { host.performance.sample(index, pressure: 0, hardware: hardware) }
        } else if pressure >= bank.pressThreshold(for: index) {
            controlPads.insert(index)
            host.schedulePadFeedback()
            if page?.mode == "Step" && selectHeld {
                send("pitch", ["index": Int(bank.notes[index])])
            } else {
                let vel = Int(host.velocityMode.velocity(peak: pressure, response: host.padResponse, pad: index))
                send("padDown", ["index": index, "fine": host.shiftHeld, "record": recordHeld,
                                 "erase": eraseHeld, "velocity": vel])
            }
        }
        return true
    }

    func resetPads() {
        for i in controlPads { send("padUp", ["index": i]) }
        controlPads.removeAll()
        selectHeld = false
        recordHeld = false
        eraseHeld = false
        swingHeld = false
        muteHeld = false
        soloHeld = false
    }

    func axis(_ step: Int) {
        if masterMode == .volume {
            host.sendVolume("parameter.nudge", steps: step)
            return
        }
        if masterMode == .tempo {
            host.bridge?.command("transport.tempo_nudge", session: host.session, fields: ["delta": step, "fine": host.shiftHeld])
            return
        }
        if masterMode == .swing {
            host.bridge?.command("transport.swing_nudge", session: host.session, fields: ["delta": step])
            return
        }
        if page?.mode == "Browser" && pigmentsBrowserActive {
            host.pigments.step(step)
            return
        }
        send(swingHeld && page?.mode == "Step" ? "swing" : "axis", ["axis": "horizontal", "delta": step])
    }

    func strip(_ position: Int?) {
        switch stripMode {
        case .pitch:
            let bend = position.map { max(0, min(16383, $0)) } ?? 8192
            try? host.midi?.sendPitchBend(bend)
        case .mod:
            guard let pos = position else { return }
            let val = UInt8(max(0, min(127, pos * 127 / 16383)))
            try? host.midi?.sendCC(1, value: val)
        case .perform:
            guard let pos = position else { return }
            let norm = Double(max(0, min(16383, pos))) / 16383.0
            host.bridge?.command("perform.set", session: host.session, fields: ["value": norm])
        case .notes:
            guard let pos = position else {
                if let prev = lastStrumPitch {
                    try? host.midi?.send([0x80, prev, 0])
                    lastStrumPitch = nil
                }
                return
            }
            let active = host.bank.activePitches
            let pool: [UInt8] = active.isEmpty ? host.bank.notes.filter { $0 < 128 }.sorted() : active
            guard !pool.isEmpty else { return }
            let idx = min(pool.count - 1, max(0, pos * pool.count / 16384))
            let pitch = pool[idx]
            if pitch != lastStrumPitch {
                if let prev = lastStrumPitch { try? host.midi?.send([0x80, prev, 0]) }
                try? host.midi?.send([0x90, pitch, 100])
                lastStrumPitch = pitch
            }
        }
    }

    func allowsHardwareTurn(_ index: Int) -> Bool {
        guard pendingMode == nil, !blockedTouches.contains(index) else { return false }
        guard touched.contains(index) else { return true }
        switch page?.mode ?? "Drum" {
        case "Drum": return index != 0 || host.gesture != nil
        case "Mixer", "Device", "Channel": return tokens[index] != nil
        default: return true
        }
    }

    func turn(_ index: Int, delta: Int, span: Int) -> Bool {
        guard allowsHardwareTurn(index) else { return true }
        guard let page, page.mode != "Drum" else { return false }
        guard ["Mixer", "Device", "Channel", "Step"].contains(page.mode) else { return true }
        guard remainder.indices.contains(index), span > 0 else { return true }
        remainder[index] += Double(delta) * 127 / Double(span)
        let steps = Int(remainder[index])
        if steps != 0 {
            remainder[index] -= Double(steps)
            send("nudge", ["index": index, "delta": steps, "gesture": tokens[index] ?? "", "fine": host.shiftHeld])
        }
        return true
    }

    func heartbeat(_ now: Double) {
        guard now - lastHeartbeat >= 0.2 else { return }
        lastHeartbeat = now
        for (i, token) in tokens { send("held", ["index": i, "gesture": token]) }
    }

    func resetHardwareTouches() {
        touched.removeAll()
        blockedTouches.removeAll()
    }

    func cancelTouches() {
        blockedTouches = touched
        for (i, token) in tokens { send("release", ["index": i, "gesture": token]) }
        tokens.removeAll()
        remainder = Array(repeating: 0, count: 8)
    }
}
