import AppKit
import MK3Kit
import PanelKit
import PadKit

final class PageControls: NSObject {
    unowned let host: Host
    private(set) var page: ControlPage? { didSet { updatePadRouting() } }
    private let waveforms = WaveformCache()
    private var requestedFile: String?
    private(set) var waveform: Waveform?
    private func selectFile(_ path: String?) {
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

    @objc private func reloadMappings() { loadMappings() }
    @objc private func restoreMappings() { loadMappings(restore: true) }

    private func mapped(_ control: String) -> Bool {
        guard let b = mappings.match(control, mode: page?.mode ?? "Drum", shift: host.shiftHeld) else { return false }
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
    var selectHeld = false
    var recordHeld = false
    var eraseHeld = false
    var swingHeld = false
    private(set) var controlPads = Set<Int>() { didSet { updatePadRouting() } }
    private var touched = Set<Int>()
    private var blockedTouches = Set<Int>()
    private var remainder = Array(repeating: 0.0, count: 8)
    private var pendingMode: String? { didSet { updatePadRouting() } }
    private func updatePadRouting() {
        host.input.setControlPage(pendingMode != nil || !controlPads.isEmpty || page?.mode == "Step" || page?.mode == "Session")
    }
    private var lastHeartbeat = 0.0

    init(host: Host) { self.host = host }

    func prepare() { loadMappings() }

    private func showMode(_ mode: String) {
        chooser.selectedSegment = modes.firstIndex(of: mode) ?? 0
    }

    func reset() {
        selectFile(nil)
        page = nil
        clockOffset = nil
        updateAnchor(nil)
        pendingMode = nil
        tokens.removeAll()
        blockedTouches = touched
        remainder = Array(repeating: 0, count: 8)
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
        page = next
        selectFile(next.mode == "Browser" ? next.localFile : nil)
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
        if mode != page?.mode { host.panicNotes(); recordHeld = false }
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

    static let modeButtons: [MK3Button: String] = [.padMode: "Drum", .mixer: "Mixer", .plugin: "Device", .scene: "Session",
                                                   .keyboard: "Keys", .step: "Step", .browser: "Browser"]

    func button(_ button: MK3Button, down: Bool) -> Bool {
        if down && mapped(button.identifier) { return true }
        defer { if [.select, .erase, .swing, .rec].contains(button) { host.updateLEDs() } }
        if button == .rec && page?.mode == "Session" {
            recordHeld = down
            return true
        }
        if button == .select { selectHeld = down }
        if button == .erase { eraseHeld = down }
        if button == .swing { swingHeld = down }
        if let mode = Self.modeButtons[button] {
            if down { select(mode) }
            return true
        }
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
            guard let page, page.mode != "Drum" || pendingMode != nil else { return false }
            if down && pendingMode == nil && ["Mixer", "Device"].contains(page.mode) {
                let token = UUID().uuidString
                tokens[i] = token
                send("touch", ["gesture": token, "index": i])
            }
            return true
        }
        guard let page, page.mode != "Drum" || pendingMode != nil else { return false }
        if let i = button.displayButtonIndex {
            if down { send("soft", ["index": i]) }
            return true
        }
        switch button {
        case .arrowLeft, .arrowRight:
            if down { send("bank", ["delta": button == .arrowLeft ? -1 : 1]) }
        case .navLeft, .navRight, .navUp, .navDown:
            if down { send("axis", ["axis": [.navUp,.navDown].contains(button) ? "vertical" : "horizontal",
                                    "delta": [.navLeft,.navUp].contains(button) ? -1 : 1]) }
        case .navPush:
            if down { send("push") }
        default: return false
        }
        return true
    }

    func pad(_ index: Int, pressure: Int, hardware: Bool = false) -> Bool {
        let bank = host.bank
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
    }

    func axis(_ step: Int) { send(swingHeld && page?.mode == "Step" ? "swing" : "axis", ["axis": "horizontal", "delta": step]) }

    func allowsHardwareTurn(_ index: Int) -> Bool {
        guard pendingMode == nil, !blockedTouches.contains(index) else { return false }
        guard touched.contains(index) else { return true }
        switch page?.mode ?? "Drum" {
        case "Drum": return index != 0 || host.gesture != nil
        case "Mixer", "Device": return tokens[index] != nil
        default: return true
        }
    }

    func turn(_ index: Int, delta: Int, span: Int) -> Bool {
        guard allowsHardwareTurn(index) else { return true }
        guard let page, page.mode != "Drum" else { return false }
        guard ["Mixer", "Device", "Step"].contains(page.mode) else { return true }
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

    private var window: NSWindow?

    @objc func showControls() {
        if let window { window.makeKeyAndOrderFront(nil); return }
        func key(_ title: String, tag: Int, symbol: String? = nil, width: CGFloat? = nil) -> NSButton {
            let button = NSButton(title: title, target: self, action: #selector(desktopControl(_:)))
            if let symbol {
                button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: title)
                button.imagePosition = .imageOnly
                button.toolTip = title
            }
            button.bezelStyle = .push
            button.tag = tag
            if let width { button.widthAnchor.constraint(equalToConstant: width).isActive = true }
            return button
        }
        func screenRow(_ title: String, _ keys: [NSButton]) -> NSStackView {
            let label = Text.label(title, size: 12, color: Theme.secondaryText)
            label.widthAnchor.constraint(equalToConstant: 66).isActive = true
            let buttons = Controls.hstack(keys, spacing: 6)
            buttons.distribution = .fillEqually
            buttons.setHuggingPriority(.defaultLow, for: .horizontal)
            for key in keys { key.widthAnchor.constraint(greaterThanOrEqualToConstant: 50).isActive = true }
            return Controls.hstack([label, buttons], spacing: 6)
        }
        let screen = Controls.column([
            screenRow("Buttons", (0..<8).map { key(String($0 + 1), tag: $0) }),
            screenRow("Encoders", (0..<8).map { key("Encoder \($0 + 1) up", tag: 16 + $0, symbol: "plus") }),
            screenRow("", (0..<8).map { key("Encoder \($0 + 1) down", tag: 8 + $0, symbol: "minus") })
        ], spacing: 6, insets: NSEdgeInsetsZero)

        let empty = NSGridCell.emptyContentView
        let cross = NSGridView(views: [
            [empty, key("Up", tag: 28, symbol: "chevron.up", width: 40), empty],
            [key("Left", tag: 26, symbol: "chevron.left", width: 40), key("Push", tag: 30, symbol: "circle.fill", width: 40),
             key("Right", tag: 27, symbol: "chevron.right", width: 40)],
            [empty, key("Down", tag: 29, symbol: "chevron.down", width: 40), empty]
        ])
        cross.columnSpacing = 4
        cross.rowSpacing = 4
        let banks = Controls.row(Text.label("Bank", size: 12, color: Theme.secondaryText),
                                 [key("Previous bank", tag: 24, symbol: "chevron.left", width: 40),
                                  key("Next bank", tag: 25, symbol: "chevron.right", width: 40)])

        let pads = NSGridView(views: (0..<4).map { row in
            (0..<4).map { col -> NSView in
                let index = row * 4 + col
                let number = (3 - row) * 4 + col + 1
                let pad = NSButton(title: String(number), target: self, action: #selector(desktopPad(_:)))
                pad.bezelStyle = .flexiblePush
                pad.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                pad.tag = index
                pad.setAccessibilityLabel("Pad \(number)")
                NSLayoutConstraint.activate([pad.widthAnchor.constraint(equalToConstant: 58),
                                             pad.heightAnchor.constraint(equalToConstant: 50)])
                return pad
            }
        })
        pads.columnSpacing = 6
        pads.rowSpacing = 6

        let modifiers = NSStackView(views: ["Shift", "Select", "Erase", "Swing", "Rec"].enumerated().map { i, name in
            let button = NSButton(title: name, target: self, action: #selector(modifier(_:)))
            button.setButtonType(.pushOnPushOff)
            button.bezelStyle = .push
            button.tag = i
            if i == 4 { button.toolTip = "Hold REC: record into an empty slot" }
            return button
        })
        modifiers.orientation = .vertical
        modifiers.spacing = 6
        for button in modifiers.arrangedSubviews {
            button.widthAnchor.constraint(equalTo: modifiers.widthAnchor).isActive = true
        }

        let shortcuts = Controls.row(Controls.hstack([
            Controls.push("Group A", target: self, action: #selector(groupA)),
            Controls.push("Reload", target: self, action: #selector(reloadMappings)),
            Controls.push("Restore Defaults", target: self, action: #selector(restoreMappings))
        ]), [mappingStatus])

        let navigation = Card("Navigation", rows: [banks, Controls.centered(cross)])
        let modifierCard = Card("Modifiers", rows: [modifiers])
        let lower = Controls.hstack([Card("Pads", rows: [pads]), navigation, modifierCard], spacing: 12)
        lower.alignment = .top
        for card in lower.arrangedSubviews { card.bottomAnchor.constraint(equalTo: lower.bottomAnchor).isActive = true }
        navigation.widthAnchor.constraint(equalTo: modifierCard.widthAnchor, multiplier: 1.35).isActive = true
        let column = Controls.column([Card("Screen", rows: [screen]), lower, Card("Shortcuts", rows: [shortcuts])],
                                     spacing: 12, insets: NSEdgeInsets(top: 8, left: 16, bottom: 16, right: 16))

        let panel = Host.makeWindow(title: "Controller", content: column, utility: true)
        panel.makeKeyAndOrderFront(nil)
        window = panel
    }

    @objc private func groupA() { _ = mapped("g1") }
    @objc private func modifier(_ sender: NSButton) {
        guard !host.inputStarted else { sender.state = .off; return }
        let on = sender.state == .on
        defer { host.updateLEDs() }
        switch sender.tag {
        case 0: host.shiftHeld = on
        case 1: selectHeld = on
        case 2: eraseHeld = on
        case 3: swingHeld = on
        default: recordHeld = on
        }
    }

    @objc private func desktopPad(_ button: NSButton) {
        guard !host.inputStarted else { return }
        let i = button.tag
        button.isEnabled = false
        host.samplePad(i, pressure: 2048)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
            if !self.host.inputStarted { self.host.samplePad(i, pressure: 0) }
            button.isEnabled = true
        }
    }

    @objc private func desktopControl(_ button: NSButton) {
        let i = button.tag % 8
        switch button.tag / 8 {
        case 0: send("soft", ["index": i])
        case 1, 2: send("nudge", ["index": i, "delta": button.tag < 16 ? -1 : 1, "fine": host.shiftHeld])
        default:
            let buttons: [MK3Button] = [.arrowLeft,.arrowRight,.navLeft,.navRight,.navUp,.navDown,.navPush]
            _ = self.button(buttons[i], down: true)
        }
    }
}
