import AppKit
import MK3Kit
import PanelKit
import PadKit

final class PageControls: NSObject {
    unowned let host: Host
    private(set) var page: ControlPage?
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
    let chooser = NSPopUpButton()
    let modes = ShortcutProfile.modes
    private var mappings = ShortcutProfile.factory
    private let mappingURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("MK3Live/mappings.json")
    private let mappingStatus = NSTextField(wrappingLabelWithString: "")
    private func loadMappings(restore: Bool = false) {
        do {
            if restore || !FileManager.default.fileExists(atPath: mappingURL.path) {
                try ShortcutProfile.restore(mappingURL)
            }
            mappings = try ShortcutProfile.read(mappingURL)
            mappingStatus.stringValue = "Loaded " + String(mappings.bindings.count) + " personal shortcuts"
        } catch { mappingStatus.stringValue = error.localizedDescription }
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
    private(set) var controlPads = Set<Int>()
    private var touched = Set<Int>()
    private var blockedTouches = Set<Int>()
    private var remainder = Array(repeating: 0.0, count: 8)
    private var pendingMode: String?
    private var lastHeartbeat = 0.0

    init(host: Host) { self.host = host }

    func toolbar() -> NSView {
        loadMappings()
        chooser.addItems(withTitles: modes)
        chooser.target = self
        chooser.action = #selector(choose)
        chooser.setAccessibilityLabel("Controller page")
        return NSStackView(views: [chooser, NSButton(title: "Controller controls", target: self, action: #selector(showControls))])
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
        chooser.selectItem(withTitle: "Drum")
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
        if pendingMode == nil { chooser.selectItem(withTitle: next.mode) }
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

    @objc func choose() { select(chooser.titleOfSelectedItem ?? "Drum") }

    func select(_ mode: String) {
        guard host.session != nil, modes.contains(mode) else { reset(); return }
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

    func pad(_ index: Int, pressure: Int) -> Bool {
        if pressure <= host.bank.release && controlPads.remove(index) != nil {
            host.schedulePadFeedback()
            send("padUp", ["index": index])
            return true
        }
        if controlPads.contains(index) { return true }
        if host.shiftHeld && (index == 12 || index == 13) && !host.bank.isDown(index) {
            return false   // PadBank owns both edges of the Undo/Redo chord.
        }
        guard pendingMode != nil || ["Session", "Step"].contains(page?.mode ?? "") else { return false }
        if host.bank.isDown(index) {
            if pressure <= host.bank.release { _ = host.bank.sample(index, pressure: 0) }
        } else if pressure >= host.bank.press {
            controlPads.insert(index)
            host.schedulePadFeedback()
            if page?.mode == "Step" && selectHeld {
                send("pitch", ["index": Int(host.bank.notes[index])])
            } else { send("padDown", ["index": index, "fine": host.shiftHeld, "record": recordHeld, "erase": eraseHeld]) }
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

    private var window: NSPanel?
    @objc private func showControls() {
        if let window { window.makeKeyAndOrderFront(nil); return }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.spacing = 8
        for (row, labels) in [["1","2","3","4","5","6","7","8"],
                              ["−1","−2","−3","−4","−5","−6","−7","−8"],
                              ["+1","+2","+3","+4","+5","+6","+7","+8"],
                              ["Bank ‹","Bank ›","←","→","↑","↓","Push"]].enumerated() {
            let buttons = labels.enumerated().map { column, label in
                let button = NSButton(title: label, target: self, action: #selector(desktopControl(_:)))
                button.tag = row * 8 + column
                return button
            }
            stack.addArrangedSubview(NSStackView(views: buttons))
        }
        for row in 0..<4 {
            let buttons = (0..<4).map { col in
                let i = row * 4 + col
                let b = NSButton(title: "Pad " + String((3 - row) * 4 + col + 1), target: self, action: #selector(desktopPad(_:)))
                b.tag = i
                return b
            }
            stack.addArrangedSubview(NSStackView(views: buttons))
        }
        stack.addArrangedSubview(NSStackView(views: ["Shift", "Select", "Erase", "Swing", "Record empty slot"].enumerated().map { i, name in
            let button = NSButton(checkboxWithTitle: name, target: self, action: #selector(modifier(_:)))
            button.tag = i
            return button
        }))
        stack.addArrangedSubview(NSStackView(views: [
            NSButton(title: "Group A shortcut", target: self, action: #selector(groupA)),
            NSButton(title: "Reload mappings", target: self, action: #selector(reloadMappings)),
            NSButton(title: "Restore factory mappings", target: self, action: #selector(restoreMappings))
        ]))
        stack.addArrangedSubview(mappingStatus)
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled,.closable,.utilityWindow], backing: .buffered, defer: false)
        panel.title = "Page buttons and encoders"
        panel.contentView = stack
        panel.setContentSize(stack.fittingSize)
        panel.isReleasedWhenClosed = false
        panel.center()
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
