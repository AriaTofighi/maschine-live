import AppKit
import MK3Kit
import PanelKit
import PadKit
import ControlLink

final class PageControls: NSObject {
    /// Arrange clip edits name the clip the display showed as the target, so Live can refuse a stale one.
    private func clipTargetFields(_ page: ControlPage) -> [String: Any] {
        var fields: [String: Any] = ["generation": page.generation]
        if let start = page.arrange?.targetStart, let end = page.arrange?.targetEnd {
            fields["start"] = start
            fields["end"] = end
        }
        return fields
    }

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
    private let clipWaveforms = WaveformCache()
    private var requestedClipFile: String?
    private(set) var clipWaveform: Waveform?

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

    func selectClipWaveformFile(_ path: String?) {
        guard path != requestedClipFile else { return }
        requestedClipFile = path
        clipWaveform = nil
        clipWaveforms.load(path) { [weak self] waveform in
            guard let self, self.requestedClipFile == path else { return }
            self.clipWaveform = waveform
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
        // Don't intercept Group A-H when a track modifier (MUTE/SOLO/SELECT/ERASE/DUPLICATE) is held!
        if (muteHeld || soloHeld || selectHeld || eraseHeld || duplicateHeld) && control.hasPrefix("g") { return false }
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
    private(set) var patternHeld = false
    private(set) var eventsHeld = false
    private var menuUsed = false
    private var menuPressedAt: UInt64 = 0
    static let menuTapThresholdNS: UInt64 = 350_000_000
    /// What each button does on this page, shown while SHIFT is held.
    var legend: [LegendLine]?
    var recordHeld = false
    var eraseHeld = false
    var swingHeld = false
    var muteHeld = false
    private var autoHeld = false
    private var autoWriting = false
    var soloHeld = false
    var duplicateHeld = false
    private var muteUsedAsChord = false
    private var soloUsedAsChord = false
    private var duplicateUsedAsChord = false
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
    private var padGate = PadTriggerGate()
    private var controlPadPeaks = [Int: Int]()
    private var pendingPadReleases = [Int: (startedAt: UInt64, item: DispatchWorkItem)]()
    var clock: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    var onCommand: ((String, [String: Any]) -> Void)?
    private(set) var touched = Set<Int>()
    private var blockedTouches = Set<Int>()
    private var remainder = Array(repeating: 0.0, count: 8)
    private var pendingMode: String? { didSet { updatePadRouting() } }

    private func updatePadRouting() {
        let drumModifierPad = (page?.mode == "Drum" || host.activePadMode == "Drum") && (muteHeld || soloHeld || selectHeld || eraseHeld)
        host.input.setControlPage(pendingMode != nil || !controlPads.isEmpty || page?.mode == "Step" || page?.mode == "Session" || drumModifierPad || host.noteRepeater.isEnabled || host.activeEditor?.modAssignActive == true)
    }

    /// Pads held as mod sources while SAMPLING is held in the Pigments editor.
    private var modPads = Set<Int>()

    /// The Device page is showing a sound editor (Pigments or a native synth), or the New synth menu is open.
    var editorOn: Bool { host.nativeEditor.launcherOpen || (page?.mode == "Device" && pendingMode == nil && host.activeEditor != nil) }

    private var lastHeartbeat = 0.0
    private var lastStrumPitch: UInt8?

    init(host: Host) { self.host = host }

    func prepare() { loadMappings() }

    private func showMode(_ mode: String) {
        chooser.selectedSegment = modes.firstIndex(of: mode) ?? 0
    }

    func reset() {
        host.device.releaseLatches()
        selectWaveformFile(nil)
        selectClipWaveformFile(nil)
        pigmentsBrowserActive = false
        page = nil
        clockOffset = nil
        updateAnchor(nil)
        pendingMode = nil
        patternHeld = false
        eventsHeld = false
        duplicateHeld = false
        duplicateUsedAsChord = false
        menuUsed = false
        legend = nil
        soundKnobsTimer?.invalidate()
        soundKnobsTimer = nil
        soundKnobsUntil = 0
        arrangeHudTimer?.invalidate()
        arrangeHudTimer = nil
        arrangeHudUntil = 0
        lastSoundGeneration = nil
        browserRemainder = Array(repeating: 0.0, count: 4)
        loopRemainder = Array(repeating: 0.0, count: 4)
        for pending in pendingPadReleases.values { pending.item.cancel() }
        pendingPadReleases.removeAll()
        controlPadPeaks.removeAll()
        padGate.reset()
        modPads.removeAll()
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
            selectWaveformFile(next.mode == "Browser" || next.workspace == "Slices" ? next.localFile : nil)
        }
        updateAnchor(next.mode == "Step" ? next.clock : nil)
        if pendingMode == next.mode { pendingMode = nil }
        if pendingMode == nil { showMode(next.mode) }
    }

    /// Invalidate held knob gestures whenever the sound target or bank changes on a pad page.
    private var lastSoundGeneration: Int?

    func receiveSound(_ next: ControlPage?) {
        let nextGen = next?.generation
        if soundPage && lastSoundGeneration != nil && lastSoundGeneration != nextGen {
            blockedTouches = touched
            tokens.removeAll()
            remainder = Array(repeating: 0, count: 8)
        }
        lastSoundGeneration = nextGen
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

    /// Switch screens from the host (the New synth menu goes to Device once it asked Live for a synth).
    func showPage(_ mode: String) {
        guard page?.mode != mode else { return }
        masterMode = .nav
        select(mode)
    }

    func select(_ mode: String, workspace: String = "") {
        guard host.session != nil, modes.contains(mode) else { reset(); return }
        host.input.setControlPage(true)
        if mode != page?.mode {
            // Only flush held performance notes if switching into a control-pad mode (Step/Session) or changing pad modes.
            if ["Session", "Step", "Drum", "Keys", "Chords"].contains(mode) { host.panicNotes() }
            recordHeld = false
        }
        if mode != "Browser" && pigmentsBrowserActive { pigmentsBrowserActive = false }
        for pending in pendingPadReleases.values { pending.item.cancel() }
        pendingPadReleases.removeAll()
        controlPadPeaks.removeAll()
        soundKnobsTimer?.invalidate()
        soundKnobsTimer = nil
        soundKnobsUntil = 0
        arrangeHudTimer?.invalidate()
        arrangeHudTimer = nil
        arrangeHudUntil = 0
        host.endTouch()
        cancelTouches()
        pendingMode = mode
        dispatch("page.mode", fields: ["mode": mode, "workspace": workspace])
    }

    func send(_ action: String, _ fields: [String: Any] = [:]) {
        guard let page, pendingMode == nil else { return }
        var command = fields
        command["generation"] = page.generation
        host.bridge?.command("page." + action, session: host.session, fields: command)
    }

    private func dispatch(_ action: String, fields: [String: Any] = [:]) {
        onCommand?(action, fields)
        host.bridge?.command(action, session: host.session, fields: fields)
    }

    static let modeButtons: [MK3Button: String] = [
        .padMode: "Drum", .mixer: "Mixer", .plugin: "Device", .channelMidi: "Channel",
        .scene: "Session", .keyboard: "Keys", .chords: "Chords", .step: "Step", .browser: "Browser"
    ]

    func canLatchMenu(_ button: MK3Button) -> Bool {
        guard (button == .pattern && patternHeld) || (button == .events && eventsHeld) else { return false }
        let now = clock()
        return now >= menuPressedAt && now - menuPressedAt >= Self.menuTapThresholdNS
    }

    func button(_ button: MK3Button, down: Bool) -> Bool {
        if down && mapped(button.identifier) { return true }
        defer {
            if [.select, .erase, .swing, .rec, .mute, .solo, .duplicate, .volume, .tempo, .noteRepeat,
                .pitch, .mod, .performFX, .notes, .pattern, .events, .sampling, .fileSave].contains(button) {
                updatePadRouting()
                host.updateLEDs()
                host.updateLiveFaces()
            }
        }

        // PATTERN and EVENTS: hold for a menu on D1–D8 (and Knobs 1–4 / ◀ ▶ in Arrangement).
        // Quick tap creates a clip in Session View or opens the clip editor (EVENTS). In Arrangement View,
        // releasing PATTERN never shifts the loop brace — use PATTERN + ◀ / ▶ for sections.
        if button == .pattern || button == .events {
            let isPattern = button == .pattern
            if down {
                patternHeld = isPattern
                eventsHeld = !isPattern
                menuUsed = false
                menuPressedAt = clock()
                loopRemainder = Array(repeating: 0.0, count: 4)
            } else if isPattern ? patternHeld : eventsHeld {
                let quickTap = !menuUsed && !canLatchMenu(button)
                patternHeld = false
                eventsHeld = false
                loopRemainder = Array(repeating: 0.0, count: 4)
                if quickTap {
                    if isPattern {
                        dispatch("clip.create")
                    } else {
                        if host.shiftHeld { dispatch("clip.quantize", fields: ["amount": 0.5]) }
                        else { select("Channel", workspace: "Events") }
                    }
                }
            }
            return true
        }
        if patternHeld || eventsHeld, let i = button.displayButtonIndex {
            if down {
                menuUsed = true
                chooseMenu(i)
            }
            return true
        }
        if patternHeld && host.arranger, button == .arrowLeft || button == .arrowRight {
            if down {
                menuUsed = true
                host.bridge?.command("loop.shift", session: host.session,
                                     fields: ["delta": button == .arrowLeft ? -1 : 1])
            }
            return true
        }
        if patternHeld && host.arranger && button == .navPush {
            if down {
                menuUsed = true
                dispatch("loop.fit_clip")
            }
            return true
        }

        // SHIFT + ◀ ▶ on Drum, Keys and Chords: the sound's previous or next knob bank.
        if host.shiftHeld, soundPage, button == .arrowLeft || button == .arrowRight {
            if down, let sound = host.sound {
                host.bridge?.command("sound.bank", session: host.session,
                                     fields: ["delta": button == .arrowLeft ? -1 : 1, "generation": sound.generation])
                showSoundKnobs()
            }
            return true
        }

        // Note Repeat button
        if button == .noteRepeat {
            host.noteRepeater.setHeld(down, shift: host.shiftHeld)
            return true
        }

        // While Note Repeat is on: D1–D4 pick the division, D5 toggles triplets,
        // D6–D8 pick the arp direction on Keys/Chords, D8 latches on Drum.
        if host.noteRepeater.isEnabled, page?.mode != "Browser", let i = button.displayButtonIndex {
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
            if down {
                if host.shiftHeld, let page, page.mode == "Arrange" {
                    // Live replies with a message when it isn't in Arrangement View or nothing is selected.
                    muteUsedAsChord = true
                    host.bridge?.command("clip.mute", session: host.session, fields: clipTargetFields(page))
                } else {
                    muteHeld = true
                    muteUsedAsChord = false
                }
            }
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

        // Sound editors: sections, sub-pages, Structure, mod assign, snapshots, Save; SHIFT + PLUG-IN: New synth menu.
        if down {
            if button == .sampling && !editorOn { select("Channel", workspace: "Sampling"); return true }
            if button == .auto && host.shiftHeld { select("Channel", workspace: "Automation"); return true }
            if button == .lock && host.shiftHeld { select("Channel", workspace: "Lock"); return true }
            if button == .channelMidi && !host.shiftHeld && page?.mode == "Channel" && page?.workspace == nil {
                select("Channel", workspace: "Routing")
                return true
            }
        }
        if let handled = soundEditorButton(button, down: down) {
            host.updateLiveFaces()
            host.updateLEDs()
            return handled
        }

        // Group A–H: Direct Track Select (or Mute/Solo/Duplicate/Arm with modifier, or Shift+A-H bank)
        if let groupIdx = button.groupIndex {
            if down {
                if eraseHeld {
                    host.bridge?.command("track.delete", session: host.session, fields: ["index": groupIdx])
                } else if duplicateHeld {
                    duplicateUsedAsChord = true
                    dispatch("track.duplicate", fields: ["index": groupIdx])
                } else if muteHeld {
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

        if button == .duplicate {
            if down {
                if eraseHeld {
                    duplicateUsedAsChord = true
                    dispatch("clip.delete")
                } else {
                    duplicateHeld = true
                    duplicateUsedAsChord = false
                }
            } else {
                duplicateHeld = false
                if !duplicateUsedAsChord {
                    dispatch("clip.duplicate", fields: ["section": host.shiftHeld])
                }
            }
            return true
        }

        if button == .auto {
            if down {
                autoHeld = true
            } else if autoHeld {
                let command = autoWriting ? "transport.auto_end" : "transport.auto_arm"
                host.bridge?.command(command, session: host.session, fields: [:])
                autoHeld = false
                autoWriting = false
            }
            return true
        }

        // Global songwriting action buttons
        if down {
            switch button {
            case .arranger:
                if host.shiftHeld { host.bridge?.command("view.toggle_arranger", session: host.session, fields: [:]) }
                else {
                    masterMode = .nav
                    if page?.mode == "Arrange" { select("Session", workspace: "Sections") }
                    else { select("Arrange") }
                }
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
            case .macroSet:
                host.bridge?.command("rack.variation", session: host.session, fields: ["store": host.shiftHeld])
                return true
            case .variation:
                host.bridge?.command("rack.randomize", session: host.session, fields: [:])
                return true
            default: break
            }
        }

        // REC records where the pads play on every page (Session uses it as a modifier).
        // SHIFT + REC captures MIDI; ERASE + REC retries while recording in Arrangement, else deletes the clip.
        if button == .rec {
            if page?.mode == "Session" && page?.workspace != "Sections" {
                if down && host.shiftHeld {
                    dispatch("transport.perform")
                } else {
                    recordHeld = down
                }
                return true
            }
            if down {
                if eraseHeld {
                    if host.arranger && host.sessionRecordOn && host.livePlaying {
                        dispatch("transport.retry_take")
                    } else {
                        dispatch("clip.delete")
                    }
                } else {
                    host.bridge?.command(host.shiftHeld ? "transport.capture" : "transport.record",
                                         session: host.session, fields: [:])
                }
            }
            return true
        }

        // Mode buttons (Top Screen Modes + Pad Modes)
        if let mode = Self.modeButtons[button] {
            if down {
                if button == .scene && host.shiftHeld {
                    dispatch("arrange.stamp_scene")
                    return true
                }
                if button == .channelMidi && host.shiftHeld {
                    host.bridge?.command("track.new_midi", session: host.session, fields: [:])
                    return true
                }
                if button == .plugin && eraseHeld {
                    host.bridge?.command("device.delete", session: host.session, fields: [:])
                    return true
                }
                if button == .plugin && page?.mode == "Device" {
                    host.bridge?.command("device.toggle", session: host.session, fields: [:])
                    return true
                }
                if button == .browser && page?.mode == "Browser" && host.pigments.isAvailable {
                    // Pressing BROWSER again toggles between Live Places and Pigments NKS browser!
                    pigmentsBrowserActive.toggle()
                    return true
                }
                masterMode = .nav
                if button == .scene && page?.mode == "Session" && page?.workspace == nil {
                    select("Session", workspace: "Patterns")
                } else {
                    select(mode)
                }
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
                if let token = tokens.removeValue(forKey: i) { knob("release", ["gesture": token, "index": i]) }
                showSoundKnobs()
                showArrangeHud()
            }
            host.updateLiveFaces(continuous: true)
            guard let page else { return false }
            if down && pendingMode == nil && editorOn && host.activeEditor?.knobTouched(i, erase: eraseHeld) == .handled {
                host.updateLiveFaces(continuous: true)
                return true
            }
            if down && pendingMode == nil && page.mode == "Arrange" {
                showArrangeHud()
                if i >= 6 {
                    let token = UUID().uuidString
                    tokens[i] = token
                    knob("touch", ["gesture": token, "index": i])
                }
                host.updateLiveFaces(continuous: true)
                return true
            }
            if down && pendingMode == nil && (["Mixer", "Device", "Channel"].contains(page.mode) || soundPage) {
                let token = UUID().uuidString
                tokens[i] = token
                knob("touch", ["gesture": token, "index": i])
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
        // D8 offers Make playable while the selected track isn't the one the pads play.
        if (page == nil || page?.mode == "Drum") && pendingMode == nil, let i = button.displayButtonIndex {
            if down, i < 4 {
                let action = ["edit.undo", "edit.redo", "transport.capture", "clip.quantize"][i]
                host.bridge?.command(action, session: host.session, fields: [:])
            } else if down, i == 4, host.sound != nil {
                host.bridge?.command("sound.kit", session: host.session, fields: [:])
            } else if down, i == 5, host.clipView != nil {
                host.showClipOnDrum.toggle()
                host.updateLiveFaces()
                host.updateLEDs()
            } else if down, i == 7, host.canMakePlayable {
                host.makePlayable()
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
                var fields: [String: Any] = ["index": i, "fine": host.shiftHeld]
                if page.mode == "Step" { fields["held"] = controlPads.sorted() }
                send("soft", fields)
            }
            return true
        }
        switch button {
        case .arrowLeft, .arrowRight:
            if down { send("bank", ["delta": button == .arrowLeft ? -1 : 1, "fine": host.shiftHeld]) }
        case .navLeft, .navRight, .navUp, .navDown:
            if down, page.mode == "Arrange", host.shiftHeld, [.navLeft, .navRight].contains(button) {
                var fields = clipTargetFields(page)
                fields["delta"] = button == .navLeft ? -1 : 1
                host.bridge?.command("clip.move", session: host.session, fields: fields)
                return true
            }
            if down { send("axis", ["axis": [.navUp, .navDown].contains(button) ? "vertical" : "horizontal",
                                    "delta": [.navLeft, .navUp].contains(button) ? -1 : 1, "tilt": true]) }
        case .navPush:
            if down { send("push", ["fine": host.shiftHeld]) }
        default: return false
        }
        return true
    }

    /// What each button does while the Device page is a sound editor (or the New synth menu is open). Nil leaves the
    /// button to the normal handling.
    private func soundEditorButton(_ button: MK3Button, down: Bool) -> Bool? {
        if button == .sampling && !down {
            host.pigmentsEditor.setModAssign(false)
            host.nativeEditor.setModAssign(false)
        }
        // SHIFT + PLUG-IN opens (or closes) the New synth menu from any page.
        if button == .plugin && host.shiftHeld && !eraseHeld {
            if down {
                if host.nativeEditor.launcherOpen { host.nativeEditor.closeMenu() } else {
                    host.activeEditor?.closeMenu()
                    host.nativeEditor.openLauncher()
                }
            }
            return true
        }
        guard editorOn, let editor = host.activeEditor else { return nil }
        if button == .sampling {
            editor.setModAssign(down)
            return true
        }
        if editor.menuOpen {
            switch button {
            case .navPush, .navRight: if down { editor.menuPush() }; return true
            case .navUp: if down { editor.menuMove(-1) }; return true
            case .navDown: if down { editor.menuMove(1) }; return true
            // Tilting left goes back a level, as in the Browser; it never reaches the device page (LOCK, device switch).
            case .navLeft: if down { editor.menuBack() }; return true
            // PLUG-IN closes the menu without switching Pigments off.
            case .plugin: if down { editor.closeMenu() }; return true
            case .d8, .shift, .erase, .select, .navTouch, .sampling, .play, .stop, .rec: break
            default:
                if down && button.knobTouchIndex == nil { editor.closeMenu() }
            }
        } else if button == .navPush && !host.shiftHeld {
            // A plain push would drill into the Pigments Rack, which the editor doesn't show: it opens Structure instead.
            if down { editor.encoderPush() }
            return true
        }
        switch button {
        case .arrowLeft, .arrowRight:
            if down {
                let delta = button == .arrowLeft ? -1 : 1
                if host.shiftHeld { editor.stepGroup(delta) } else { editor.stepSection(delta) }
            }
            return true
        case .d1, .d2, .d3, .d4, .d5, .d6, .d7:
            if down, let i = button.displayButtonIndex { editor.selectSubpage(i) }
            return true
        case .d8:
            if down { editor.d8(shift: host.shiftHeld) }
            return true
        case .fileSave:
            guard host.shiftHeld else { return nil }
            if down { editor.save() }
            return true
        case .macroSet:
            guard editor.hasMK3State else { return nil }
            if down { if host.shiftHeld { editor.storeSnapshot() } else { editor.recallSnapshot() } }
            return true
        case .variation:
            guard editor.hasMK3State else { return nil }
            if down { editor.randomizeSection() }
            return true
        default:
            return nil
        }
    }

    /// PATTERN + D1–D8 picks loop length/position in Arrangement or Session record length/overdub.
    /// EVENTS + D1–D4 picks the quantize grid, D5 triplets, D6 strength, D8 record quantize.
    private func chooseMenu(_ index: Int) {
        let action: String?
        var fields = [String: Any]()
        if patternHeld && host.arranger {
            switch index {
            case 0...3: action = "loop.length"; fields["bars"] = [1, 2, 4, 8][index]
            case 4: action = "loop.to_start"
            case 5: action = "loop.punch"
            case 6: action = "loop.overdub"
            case 7: action = "loop.at_playhead"
            default: action = nil
            }
        } else if patternHeld {
            switch index {
            case 0...3: action = "loop.length"; fields["bars"] = [1, 2, 4, 8][index]
            case 4: action = "loop.length"; fields["bars"] = 0
            case 7: action = "loop.overdub"
            default: action = nil
            }
        } else {
            switch index {
            case 0...3: action = "clip.grid"; fields["index"] = index
            case 4: action = "clip.triplet"
            case 5: action = "clip.strength"
            case 7: action = "clip.record_quantize"
            default: action = nil
            }
        }
        if let action { host.bridge?.command(action, session: host.session, fields: fields) }
    }

    func buttonMenu(looper: LoopSettings, arranger: Bool = false, looping: Bool = false) -> ButtonMenu? {
        if patternHeld {
            if arranger {
                var active = Set<Int>()
                let lenBars = looper.lengthBars
                for (idx, preset) in [1.0, 2.0, 4.0, 8.0].enumerated() where abs(lenBars - preset) < 0.01 && looping {
                    active.insert(idx)
                }
                if looper.punchIn == true || looper.punchOut == true { active.insert(5) }
                if looper.overdub { active.insert(6) }
                return ButtonMenu(labels: ["1 bar", "2 bars", "4 bars", "8 bars", "To bar 1", "Punch",
                                          looper.overdub ? "Layer" : "Replace", "At playhead"],
                                  active: active)
            }
            let active: Set<Int> = [looper.bars == 0 ? 4 : [1, 2, 4, 8].firstIndex(of: looper.bars) ?? 1]
            return ButtonMenu(labels: ["1 bar", "2 bars", "4 bars", "8 bars", "Until REC", "", "", "Overdub"],
                              active: active.union(looper.overdub ? [7] : []))
        }
        if eventsHeld {
            var active: Set<Int> = [looper.grid]
            if looper.triplet { active.insert(4) }
            if looper.recordQuantize { active.insert(7) }
            return ButtonMenu(labels: ["1/4", "1/8", "1/16", "1/32", "Triplet", "\(looper.strength)%", "", "Rec quantize"],
                              active: active)
        }
        return nil
    }

    private func handlePigmentsSoft(_ index: Int) {
        switch index {
        case 0: pigmentsBrowserActive = false // Switch back to Live Places
        case 1: host.pigments.cycleType(host.shiftHeld ? -1 : 1)
        case 2: host.pigments.cycleCharacter(host.shiftHeld ? -1 : 1)
        case 3:
            if host.shiftHeld { host.pigments.clearFilters() }
            else { host.pigments.cycleBank(1) }
        case 4 where host.shiftHeld: host.pigments.toggleFavorite()
        case 5 where host.shiftHeld: host.pigments.cycleCollection()
        case 4: host.pigments.schedulePreview(immediate: true)
        case 5: host.pigments.toggleAutoPreview()
        case 6: host.pigments.stopPreview(); host.pigments.status = "Preview stopped"; host.updateLiveFaces()
        case 7: host.loadCurrentPigmentsPreset()
        default: break
        }
    }

    private func cancelPendingPadRelease(_ index: Int) {
        if let pending = pendingPadReleases.removeValue(forKey: index) {
            pending.item.cancel()
        }
    }

    private func commitControlPadRelease(_ index: Int, pressure: Int, releaseLimit: Int,
                                         hardware: Bool, blockTail: Bool, nowNS: UInt64,
                                         onCommit: () -> Void) {
        cancelPendingPadRelease(index)
        let peak = controlPadPeaks.removeValue(forKey: index) ?? 0
        let wasDown = controlPads.remove(index) != nil
        if hardware {
            if wasDown {
                padGate.recordRelease(index, peak: peak, pressure: pressure,
                                      releaseLimit: releaseLimit, nowNS: nowNS, blockTail: blockTail)
            } else if blockTail {
                padGate.blockUntilRelease(index, pressure: pressure, releaseLimit: releaseLimit)
            }
        }
        if wasDown { onCommit() }
    }

    private func handleControlPadRelease(_ index: Int, pressure: Int, releaseLimit: Int,
                                         hardware: Bool, hardwareNoteOff: Bool, nowNS: UInt64,
                                         onCommit: @escaping () -> Void) {
        if hardwareNoteOff || !hardware || padGate.releaseDebounceNS == 0 {
            commitControlPadRelease(index, pressure: pressure, releaseLimit: releaseLimit,
                                    hardware: hardware, blockTail: hardwareNoteOff,
                                    nowNS: nowNS, onCommit: onCommit)
            return
        }
        if let pending = pendingPadReleases[index] {
            if nowNS >= pending.startedAt && nowNS - pending.startedAt >= padGate.releaseDebounceNS {
                commitControlPadRelease(index, pressure: pressure, releaseLimit: releaseLimit,
                                        hardware: hardware, blockTail: false,
                                        nowNS: nowNS, onCommit: onCommit)
            }
            return
        }
        var item: DispatchWorkItem!
        item = DispatchWorkItem { [weak self] in
            guard let self, self.pendingPadReleases[index]?.item === item else { return }
            let currentRelease = self.host.bank.releaseThreshold(for: index)
            self.commitControlPadRelease(index, pressure: 0, releaseLimit: currentRelease,
                                         hardware: true, blockTail: false,
                                         nowNS: self.clock(), onCommit: onCommit)
        }
        pendingPadReleases[index] = (nowNS, item)
        DispatchQueue.main.asyncAfter(deadline: .now() + .nanoseconds(Int(padGate.releaseDebounceNS)), execute: item)
    }

    private func acceptsControlPadOnset(_ index: Int, pressure: Int, pressLimit: Int, releaseLimit: Int,
                                        hardware: Bool, hardwareNoteOn: Bool, nowNS: UInt64) -> Bool {
        if hardware {
            return padGate.observeIdle(index, pressure: pressure, pressLimit: pressLimit,
                                       releaseLimit: releaseLimit, hardwareNoteOn: hardwareNoteOn, nowNS: nowNS)
        }
        return pressure >= pressLimit
    }

    func pad(_ index: Int, pressure: Int, flags: Int = 0, hardware: Bool = false) -> Bool {
        let bank = host.bank
        let pressLimit = bank.pressThreshold(for: index)
        let releaseLimit = bank.releaseThreshold(for: index)
        let nowNS = clock()
        let hardwareNoteOn = hardware && flags == 0x1 && pressure >= pressLimit
        let hardwareNoteOff = hardware && (flags == 0x2 || flags == 0x3)

        // SAMPLING held in the Pigments editor: the pads are mod sources and play nothing.
        if (host.activeEditor?.modAssignActive == true && (controlPads.contains(index) || !bank.isDown(index))) || modPads.contains(index) {
            if controlPads.contains(index) {
                if hardwareNoteOff || pressure <= releaseLimit {
                    handleControlPadRelease(index, pressure: pressure, releaseLimit: releaseLimit,
                                            hardware: hardware, hardwareNoteOff: hardwareNoteOff, nowNS: nowNS) { [weak self] in
                        self?.modPads.remove(index)
                        self?.host.schedulePadFeedback()
                    }
                    return true
                }
                cancelPendingPadRelease(index)
                controlPadPeaks[index] = max(controlPadPeaks[index] ?? 0, pressure)
                return true
            }
            if hardwareNoteOff {
                padGate.blockUntilRelease(index, pressure: pressure, releaseLimit: releaseLimit)
                return true
            }
            if acceptsControlPadOnset(index, pressure: pressure, pressLimit: pressLimit, releaseLimit: releaseLimit,
                                      hardware: hardware, hardwareNoteOn: hardwareNoteOn, nowNS: nowNS) {
                controlPads.insert(index)
                modPads.insert(index)
                controlPadPeaks[index] = pressure
                host.activeEditor?.modPad(printed: PadBank.printedIndex(index), erase: eraseHeld, page: host.shiftHeld ? 1 : 0)
                host.schedulePadFeedback()
            }
            return true
        }

        // Keep a performance press and its release on the same input path even when SHIFT changes.
        if !controlPads.contains(index) && (host.shiftHeld || bank.isDown(index)) {
            if hardwareNoteOff && bank.isDown(index) {
                padGate.recordRelease(index, peak: pressLimit, pressure: pressure, releaseLimit: releaseLimit,
                                      nowNS: nowNS, blockTail: true)
            }
            return false
        }

        // Note Repeat intercepts pads while held/latched on performance pages
        if host.noteRepeater.isEnabled && !["Session", "Step"].contains(page?.mode ?? "") {
            let pitches: [UInt8]
            if let chords = bank.chords, chords.indices.contains(index), !chords[index].isEmpty {
                pitches = chords[index]
            } else {
                pitches = bank.notes[index] < 128 ? [bank.notes[index]] : []
            }
            let vel = host.velocityMode.velocity(peak: pressure, response: host.padResponse, pad: index)
            if controlPads.contains(index) {
                if hardwareNoteOff || pressure <= releaseLimit {
                    handleControlPadRelease(index, pressure: pressure, releaseLimit: releaseLimit,
                                            hardware: hardware, hardwareNoteOff: hardwareNoteOff, nowNS: nowNS) { [weak self] in
                        self?.host.noteRepeater.updatePad(index, pitches: pitches, velocity: vel, down: false)
                        self?.host.schedulePadFeedback()
                    }
                    return true
                }
                cancelPendingPadRelease(index)
                controlPadPeaks[index] = max(controlPadPeaks[index] ?? 0, pressure)
                host.noteRepeater.updatePad(index, pitches: pitches, velocity: vel, down: true)
                host.schedulePadFeedback()
                return true
            }
            if hardwareNoteOff {
                padGate.blockUntilRelease(index, pressure: pressure, releaseLimit: releaseLimit)
                return true
            }
            if acceptsControlPadOnset(index, pressure: pressure, pressLimit: pressLimit, releaseLimit: releaseLimit,
                                      hardware: hardware, hardwareNoteOn: hardwareNoteOn, nowNS: nowNS) {
                controlPads.insert(index)
                controlPadPeaks[index] = pressure
                host.noteRepeater.updatePad(index, pitches: pitches, velocity: vel, down: true)
                host.schedulePadFeedback()
            }
            return true
        }

        // Drum Pad quick Mute / Solo / Select / Erase modifiers!
        if (page?.mode == "Drum" || host.activePadMode == "Drum") && !["Session", "Step"].contains(page?.mode ?? "") &&
            (muteHeld || soloHeld || selectHeld || eraseHeld) {
            if controlPads.contains(index) {
                if hardwareNoteOff || pressure <= releaseLimit {
                    handleControlPadRelease(index, pressure: pressure, releaseLimit: releaseLimit,
                                            hardware: hardware, hardwareNoteOff: hardwareNoteOff, nowNS: nowNS) { [weak self] in
                        self?.host.schedulePadFeedback()
                    }
                    return true
                }
                cancelPendingPadRelease(index)
                controlPadPeaks[index] = max(controlPadPeaks[index] ?? 0, pressure)
                return true
            }
            if hardwareNoteOff {
                padGate.blockUntilRelease(index, pressure: pressure, releaseLimit: releaseLimit)
                return true
            }
            if acceptsControlPadOnset(index, pressure: pressure, pressLimit: pressLimit, releaseLimit: releaseLimit,
                                      hardware: hardware, hardwareNoteOn: hardwareNoteOn, nowNS: nowNS) {
                controlPads.insert(index)
                controlPadPeaks[index] = pressure
                let note = Int(bank.notes[index])
                if muteHeld { muteUsedAsChord = true; host.drumPadAction("drum.mute", note: note) }
                else if soloHeld { soloUsedAsChord = true; host.drumPadAction("drum.solo", note: note) }
                else if selectHeld { host.drumPadAction("drum.select", note: note) }
                else if eraseHeld { host.drumPadAction("drum.clear", note: note) }
                host.schedulePadFeedback()
            }
            return true
        }

        if controlPads.contains(index) {
            if hardwareNoteOff || pressure <= releaseLimit {
                handleControlPadRelease(index, pressure: pressure, releaseLimit: releaseLimit,
                                        hardware: hardware, hardwareNoteOff: hardwareNoteOff, nowNS: nowNS) { [weak self] in
                    self?.host.schedulePadFeedback()
                    self?.send("padUp", ["index": index])
                }
                return true
            }
            cancelPendingPadRelease(index)
            controlPadPeaks[index] = max(controlPadPeaks[index] ?? 0, pressure)
            return true
        }
        guard pendingMode != nil || ["Session", "Step"].contains(page?.mode ?? "") else { return false }
        if hardwareNoteOff {
            padGate.blockUntilRelease(index, pressure: pressure, releaseLimit: releaseLimit)
            return true
        }
        if acceptsControlPadOnset(index, pressure: pressure, pressLimit: pressLimit, releaseLimit: releaseLimit,
                                         hardware: hardware, hardwareNoteOn: hardwareNoteOn, nowNS: nowNS) {
            controlPads.insert(index)
            controlPadPeaks[index] = pressure
            host.schedulePadFeedback()
            if page?.mode == "Step" && selectHeld {
                send("pitch", ["index": Int(bank.notes[index])])
            } else {
                let vel = Int(host.velocityMode.velocity(peak: pressure, response: host.padResponse, pad: index))
                send("padDown", ["index": index, "fine": host.shiftHeld, "record": recordHeld,
                                 "erase": eraseHeld, "select": selectHeld, "velocity": vel])
            }
        }
        return true
    }

    func resetPads() {
        for pending in pendingPadReleases.values { pending.item.cancel() }
        pendingPadReleases.removeAll()
        controlPadPeaks.removeAll()
        padGate.reset()
        for i in controlPads { send("padUp", ["index": i]) }
        controlPads.removeAll()
        modPads.removeAll()
        host.pigmentsEditor.setModAssign(false)
        host.nativeEditor.setModAssign(false)
        selectHeld = false
        recordHeld = false
        eraseHeld = false
        swingHeld = false
        muteHeld = false
        soloHeld = false
        if autoWriting { host.bridge?.command("transport.auto_end", session: host.session, fields: [:]) }
        autoHeld = false
        autoWriting = false
        duplicateHeld = false
        duplicateUsedAsChord = false
    }

    func axis(_ step: Int) {
        if patternHeld && host.arranger {
            menuUsed = true
            host.bridge?.command("loop.move", session: host.session, fields: ["delta": step, "fine": host.shiftHeld])
            return
        }
        if editorOn, let editor = host.activeEditor, editor.menuOpen {
            editor.menuMove(step)
            host.updateLiveFaces()
            return
        }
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
        if patternHeld && host.arranger && index < 4 { return true }
        guard pendingMode == nil, !blockedTouches.contains(index) else { return false }
        guard touched.contains(index) else { return true }
        if soundPage { return tokens[index] != nil }
        switch page?.mode ?? "Drum" {
        case "Drum": return index != 0 || host.gesture != nil
        case "Arrange": return index < 6 || tokens[index] != nil
        case "Mixer", "Device", "Channel": return tokens[index] != nil
        default: return true
        }
    }

    private(set) var arrangeHudUntil = 0.0
    private var arrangeHudTimer: Timer?

    var showsArrangeHud: Bool {
        page?.mode == "Arrange" && (!touched.isEmpty || ProcessInfo.processInfo.systemUptime < arrangeHudUntil)
    }

    private func showArrangeHud() {
        guard page?.mode == "Arrange" else { return }
        arrangeHudUntil = ProcessInfo.processInfo.systemUptime + 1.5
        arrangeHudTimer?.invalidate()
        let timer = Timer(timeInterval: 1.55, repeats: false) { [weak self] _ in self?.host.updateLiveFaces() }
        RunLoop.main.add(timer, forMode: .common)
        arrangeHudTimer = timer
    }

    /// Drum, Keys and Chords: the knobs edit the sound the pads play.
    var soundPage: Bool { ["Drum", "Keys", "Chords"].contains(page?.mode ?? "") && host.sound != nil }

    /// Show the sound's knobs on both displays while a knob is touched and for a moment after.
    private(set) var soundKnobsUntil = 0.0
    private var soundKnobsTimer: Timer?

    var showsSoundKnobs: Bool {
        soundPage && (!touched.isEmpty || ProcessInfo.processInfo.systemUptime < soundKnobsUntil)
    }

    private func showSoundKnobs() {
        guard soundPage else { return }
        soundKnobsUntil = ProcessInfo.processInfo.systemUptime + 1.5
        soundKnobsTimer?.invalidate()
        let timer = Timer(timeInterval: 1.55, repeats: false) { [weak self] _ in self?.host.updateLiveFaces() }
        RunLoop.main.add(timer, forMode: .common)
        soundKnobsTimer = timer
    }

    /// A knob gesture or turn: the sound's knobs on pad pages, the page's own knobs elsewhere.
    private func knob(_ action: String, _ fields: [String: Any]) {
        if soundPage, let sound = host.sound {
            guard pendingMode == nil else { return }
            var command = fields
            command["generation"] = sound.generation
            host.bridge?.command("sound." + action, session: host.session, fields: command)
        } else {
            send(action, fields)
        }
    }

    private var browserRemainder = Array(repeating: 0.0, count: 4)
    private var loopRemainder = Array(repeating: 0.0, count: 4)

    /// While holding PATTERN in Arrangement View: Knobs 1–4 edit Position, Left Edge, Right Edge, Playhead.
    private func turnLoopBrace(_ index: Int, delta: Int, span: Int) {
        menuUsed = true
        guard index < 4, span > 0 else { return }
        loopRemainder[index] += Double(delta) * 127 / Double(span)
        let threshold = 6.0
        let steps = Int(loopRemainder[index] / threshold)
        guard steps != 0 else { return }
        loopRemainder[index] -= Double(steps) * threshold
        let actions = ["loop.move", "loop.start", "loop.end", "loop.playhead"]
        host.bridge?.command(actions[index], session: host.session, fields: ["delta": steps, "fine": host.shiftHeld])
    }

    /// Pigments browser: knobs 1–4 pick type, character and bank, and scroll presets.
    /// Live Places: knob 1 scrolls the list.
    private func turnBrowser(_ index: Int, delta: Int, span: Int) {
        guard index < 4, span > 0 else { return }
        browserRemainder[index] += Double(delta) * 127 / Double(span)
        let threshold = index == 3 || !pigmentsBrowserActive ? 4.0 : 10.0
        let steps = Int(browserRemainder[index] / threshold)
        guard steps != 0 else { return }
        browserRemainder[index] -= Double(steps) * threshold
        if pigmentsBrowserActive {
            switch index {
            case 0: host.pigments.cycleType(steps)
            case 1: host.pigments.cycleCharacter(steps)
            case 2: host.pigments.cycleBank(steps)
            default: host.pigments.step(steps)
            }
        } else if index == 0 {
            send("axis", ["axis": "vertical", "delta": steps])
        }
    }

    func turn(_ index: Int, delta: Int, span: Int) -> Bool {
        if patternHeld && host.arranger {
            turnLoopBrace(index, delta: delta, span: span)
            return true
        }
        if editorOn, host.activeEditor?.knobTurned(index, delta: delta, span: span, fine: host.shiftHeld) == true {
            host.updateLiveFaces(continuous: true)
            return true
        }
        guard allowsHardwareTurn(index) else { return true }
        guard let page else { return false }
        if page.mode == "Browser" {
            turnBrowser(index, delta: delta, span: span)
            return true
        }
        let sound = soundPage
        guard ["Arrange", "Mixer", "Device", "Channel", "Step"].contains(page.mode) || sound else { return page.mode != "Drum" }
        guard remainder.indices.contains(index), span > 0 else { return true }
        remainder[index] += Double(delta) * 127 / Double(span)
        let threshold = (page.mode == "Arrange" && index < 6) ? 6.0 : 1.0
        let steps = Int(remainder[index] / threshold)
        if steps != 0 {
            remainder[index] -= Double(steps) * threshold
            var fields: [String: Any] = ["index": index, "delta": steps, "gesture": tokens[index] ?? "", "fine": host.shiftHeld]
            if page.mode == "Step" { fields["held"] = controlPads.sorted() }
            if autoHeld && (sound || page.mode == "Device" || page.mode == "Mixer" ||
                            (page.mode == "Channel" && page.workspace == nil)) {
                autoWriting = true
                fields["punch"] = true
            }
            knob("nudge", fields)
            if sound {
                showSoundKnobs()
                host.updateLiveFaces(continuous: true)
            } else if page.mode == "Arrange" {
                showArrangeHud()
                host.updateLiveFaces(continuous: true)
            }
        }
        return true
    }

    func heartbeat(_ now: Double) {
        guard now - lastHeartbeat >= 0.2 else { return }
        lastHeartbeat = now
        if autoWriting { host.bridge?.command("transport.auto_held", session: host.session, fields: [:]) }
        for (i, token) in tokens { knob("held", ["index": i, "gesture": token]) }
    }

    func resetHardwareTouches() {
        touched.removeAll()
        blockedTouches.removeAll()
    }

    func cancelTouches() {
        blockedTouches = touched
        for (i, token) in tokens { knob("release", ["index": i, "gesture": token]) }
        tokens.removeAll()
        remainder = Array(repeating: 0, count: 8)
    }
}

extension PadShortcut {
    var command: (action: String, fields: [String: Any]) {
        switch self {
        case .undo: return ("edit.undo", [:])
        case .redo: return ("edit.redo", [:])
        case .stepUndo: return ("edit.step_undo", [:])
        case .stepRedo: return ("edit.step_redo", [:])
        case .clear: return ("clip.clear", [:])
        case .clearAuto: return ("clip.clear_auto", [:])
        case .copy: return ("clip.copy", [:])
        case .paste: return ("clip.paste", [:])
        case .quantize: return ("clip.quantize", ["amount": 1.0])
        case .quantize50: return ("clip.quantize", ["amount": 0.5])
        case .nudgeLeft: return ("clip.nudge", ["delta": -1])
        case .nudgeRight: return ("clip.nudge", ["delta": 1])
        case .semitoneDown: return ("clip.transpose", ["semitones": -1])
        case .semitoneUp: return ("clip.transpose", ["semitones": 1])
        case .octaveDown: return ("clip.transpose", ["semitones": -12])
        case .octaveUp: return ("clip.transpose", ["semitones": 12])
        }
    }

    var color: MK3ColorGroup {
        switch self {
        case .undo, .redo: return .white
        case .stepUndo, .stepRedo: return .warmYellow
        case .quantize, .quantize50: return .cyan
        case .nudgeLeft, .nudgeRight: return .blue
        case .clear: return .red
        case .clearAuto: return .orange
        case .copy: return .green
        case .paste: return .mint
        case .semitoneDown, .semitoneUp: return .purple
        case .octaveDown, .octaveUp: return .violet
        }
    }
}
