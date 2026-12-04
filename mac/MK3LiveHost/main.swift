import AppKit
import PanelKit
import ControlLink
import MK3Kit
import PadKit
import PerformanceMIDI

final class Host: NSObject, NSApplicationDelegate {
    let hid = MK3HIDEngine()
    var bridge: LiveBridge?
    var session: String?
    var livePlaying = false
    var generation = 0
    var gesture: String?
    var residual = 0.0
    var lastHeartbeat = 0.0
    let liveStatus = Text.label("", size: 12, color: Theme.secondaryText)
    let panels = MK3DisplayEngine()
    var bank = PadBank()
    let velocityChoice = NSPopUpButton()
    var mk3Connected = false
    var displaysWanted = false
    var bridgeError: String?
    let livePill = StatusPill("Live")
    let mk3Pill = StatusPill("MK3 input", capsule: false)
    let displayPill = StatusPill("Displays", capsule: false)
    let inputState = Text.label("", size: 12, color: Theme.secondaryText)
    let displayState = Text.label("", size: 12, color: Theme.secondaryText)
    var guideWindow: NSWindow?
    let inputSwitch = NSSwitch()
    let displaySwitch = NSSwitch()
    let inputNotice = Text.caption()
    let displayNotice = Text.caption()
    let volumeValue = Text.label("", size: 12, color: Theme.secondaryText)
    let versionFooter = Text.label("", size: 11, color: Theme.tertiaryText)
    lazy var captureButton = Controls.push("Start Capture", target: self, action: #selector(toggleCapture))
    var benchWindow: NSWindow?
    var velocityMode = VelocityMode.fixed
    private var peaks = [Int: (pressure: Int, deadline: UInt64, timer: DispatchSourceTimer)]()
    lazy var controls = PageControls(host: self)
    var shiftHeld = false
    private var layoutDeferred = false
    private var nextLayout: DrumLayout?
    private var layout: DrumLayout?
    private var lastPad: Int?
    private var selectedTrack = ""
    private var tempo = 0.0
    var volume = ""
    var midi: PerformancePort?
    let status = NSTextField(labelWithString: "Hardware input is off.")
    let screens = NSTextField(labelWithString: "Displays · off")
    let events = Text.caption("No input yet")
    let linkVersion = Text.caption()
    var timing = ""
    private var commandTimings = [LiveBridge.Message]()
    private var frameTimes = [UInt64](repeating: 0, count: 2)
    let route = Text.label("", size: 11, color: Theme.tertiaryText)
    var window: NSWindow!
    var trace = [String]()
    var capturing = false
    var traceFull = false
    var latest = ""
    var frame = 0
    var inputStarted = false
    var panelReady = false
    var timer: Timer?
    private var desktopRelease: Timer?
    private(set) lazy var hitButton = Controls.push("Test Pad", target: self, action: #selector(hitPad))
    private(set) lazy var liveButtons: [NSButton] = [
        Controls.symbol("play.fill", title: "Play", target: self, action: #selector(playFromDesktop)),
        Controls.symbol("stop.fill", title: "Stop", target: self, action: #selector(stopFromDesktop)),
        Controls.symbol("minus", title: "Volume −", target: self, action: #selector(lowerVolume), size: .regular),
        Controls.symbol("plus", title: "Volume +", target: self, action: #selector(raiseVolume), size: .regular)
    ]
    lazy var sessionRecord = Controls.symbol("record.circle", title: "Session Record", target: self, action: #selector(recordSlot))
    lazy var previousBank = Controls.symbol("chevron.left", title: "Previous bank", target: self, action: #selector(bankDown), size: .regular)
    lazy var reference = Controls.push("Use Selected Rack", target: self, action: #selector(useReference))
    @objc private func useReference() { drumCommand("drum.reference") }
    lazy var nextBank = Controls.symbol("chevron.right", title: "Next bank", target: self, action: #selector(bankUp), size: .regular)
    lazy var panicButton = Controls.push("Panic", target: self, action: #selector(panicNotes))
    private let ledQueue = DispatchQueue(label: "mk3live.led")
    private let renderQueue = DispatchQueue(label: "mk3live.render")
    let previews = [DisplayPreview(label: "Left display"), DisplayPreview(label: "Right display")]
    var liveFaces: [PanelFace] = [.waiting("Waiting for Live"), .waiting("Waiting for Live")]
    var wantedFaces: [PanelFace] = []
    var submittedFaces: [PanelFace?] = [nil, nil]
    private lazy var canvases = (0..<2).map { _ in MK3DisplayProtocol.makeCanvas(antialias: true) }
    private var pixels = (0..<2).map { _ in [UInt8](repeating: 0, count: MK3DisplayProtocol.payloadBytes) }
    private var nextRender = DispatchTime.now()
    var renderPending = false
    private var padFeedbackPending = false
    let frameRate = NSSegmentedControl(labels: ["20 fps", "25 fps", "30 fps"], trackingMode: .selectOne, target: nil, action: nil)
    let panelMode = NSSegmentedControl(labels: ["Left", "Right", "Both"], trackingMode: .selectOne, target: nil, action: nil)
    let rate = Text.caption("Not measured")
    var benchTimer: Timer?
    var benchStart: UInt64 = 0
    var transfers = [0, 0]
    var ledPending = false
    var ledDirty = false
    var lockFD: Int32 = -1

    func applicationDidFinishLaunching(_ note: Notification) {
        let lockURL = FileManager.default.temporaryDirectory.appendingPathComponent("mk3live-performance.lock")
        lockFD = Darwin.open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard lockFD >= 0 && flock(lockFD, LOCK_EX | LOCK_NB) == 0 else {
            let alert = NSAlert()
            alert.messageText = "Another MK3 Live host is running or the instance lock is unavailable."
            alert.runModal()
            NSApp.terminate(nil)
            return
        }
        do {
            midi = try PerformancePort()
            route.stringValue = "MK3 Performance · Channel 1"
            route.toolTip = "MIDI unique ID \(midi!.uniqueID)"
        } catch { route.stringValue = error.localizedDescription }
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let server = try LiveBridge(keyURL: support.appendingPathComponent("MK3Live/bridge.key"))
            server.onSession = { [weak self] id in
                guard let self else { return }
                if self.session != nil {
                    self.panicNotes()
                    self.controls.resetPads()
                }
                self.controls.reset()
                self.gesture = nil
                self.generation = 0
                self.residual = 0
                self.session = id
                self.livePlaying = false
                self.selectedTrack = ""
                self.nextLayout = nil
                self.applyLayout()
                self.bridgeError = nil
                self.showVersions(script: nil)
                self.liveStatus.stringValue = ""
                self.liveFaces = Array(repeating: .waiting(id == nil ? "Waiting for Live" : "Waiting for state"), count: 2)
                self.updateDesktopControls()
                self.updateIndicators()
                self.updateLEDs()
                self.refreshPanels()
            }
            server.onTiming = { [weak self] trace in
                guard let self else { return }
                if self.commandTimings.count == 256 { self.commandTimings.removeFirst() }
                self.commandTimings.append(trace)
            }
            server.onClockOffset = { [weak self] offset in self?.controls.clockOffset = offset }
            server.onDecodedSnapshot = { [weak self] msg, drums, page in self?.receiveSnapshot(msg, drums: drums, page: page) }
            server.onMeter = { [weak self] id, generation, levels in
                guard let self, self.session == id, self.controls.applyMeters(levels, generation: generation),
                      let page = self.controls.page else { return }
                self.liveFaces = [.controls(page, panel: 0), .controls(page, panel: 1)]
                self.refreshPanels()
            }
            server.onError = { [weak self] message in
                self?.bridgeError = message
                self?.updateIndicators()
            }
            try server.start()
            bridge = server
        } catch { bridgeError = error.localizedDescription }
        buildInterface()
        refreshPanels()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(willSleep),
            name: NSWorkspace.willSleepNotification, object: nil)
        hid.onPadSample = { [weak self] pad, pressure in
            guard let self else { return }
            self.record("pad", pad, pressure)
            self.samplePad(pad, pressure: pressure)
        }
        hid.onKnobDelta = { [weak self] i, delta, span in
            guard let self else { return }
            self.record("knob", i, delta, span)
            if self.controls.turn(i, delta: delta, span: span) { return }
            if i == 0, self.session != nil, self.generation > 0 {
                self.residual += Double(delta) * 127 / Double(span)
                let steps = Int(self.residual)
                if steps != 0 {
                    self.residual -= Double(steps)
                    self.sendVolume("parameter.nudge", steps: steps)
                }
            }
        }
        hid.onEvent = { [weak self] event in
            switch event {
            case .button(let button, let down):
                if down && button == .fixedVel {
                    guard let self else { return }
                    self.velocityChoice.selectItem(at: self.velocityMode == .fixed ? 1 : 0)
                    self.changeVelocity()
                }
                if self?.controls.button(button, down: down) == true {
                    self?.record("button", button.rawValue, down ? 1 : 0)
                    return
                }
                if button == .shift { self?.shiftHeld = down; self?.updateLEDs() }
                if down && button == .rec { self?.recordSlot() }
                if down && button == .arrowLeft { self?.bankDown() }
                if down && button == .arrowRight { self?.bankUp() }
                if down && button == .tap { self?.liveAction("transport.tap") }
                if button == .knobTouch1 {
                    if down, self?.session != nil, self?.generation != 0 {
                        self?.gesture = UUID().uuidString
                        self?.lastHeartbeat = ProcessInfo.processInfo.systemUptime
                        self?.sendVolume("gesture.begin")
                    } else { self?.endTouch() }
                }
                if down, button == .play || button == .stop {
                    self?.sendTransport(playing: button == .play)
                }
                self?.record("button", button.rawValue, down ? 1 : 0)
            case .encoder(let step): self?.controls.axis(step); self?.record("encoder", 0, step)
            case .strip(let position): self?.record("strip", 0, position ?? -1)
            default: break
            }
        }
        hid.onConnected = { [weak self] connected in
            guard let self else { return }
            self.status.stringValue = connected ? "MK3 connected" : "MK3 disconnected"
            self.mk3Connected = connected
            self.updateIndicators()
            if connected { self.updateLEDs() } else {
                if self.controls.page?.mode != "Drum", self.session != nil { self.controls.select("Drum") }
                self.endTouch()
                self.releaseNotes()
                self.releasePanels()
            }
        }
        panels.onFrameWritten = { [weak self] panel, time in
            guard let self else { return }
            self.frameTimes[panel] = time
            if self.capturing { self.record("frameWritten", panel, 1) }
            guard self.benchTimer != nil, time >= self.benchStart,
                  time - self.benchStart < 5_000_000_000 else { return }
            self.transfers[panel] += 1
        }
        panels.onStatus = { [weak self] state in
            guard let self else { return }
            self.panelReady = state == .connected
            self.screens.stringValue = "Displays · \(state)"
            self.updateIndicators()
            if self.panelReady {
                self.submittedFaces = [nil, nil]
                self.renderPanels()
            } else if self.benchTimer != nil {
                self.finishBenchmark(completed: false)
            }
        }
        timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            self.controls.heartbeat(now)
            if self.gesture != nil, now - self.lastHeartbeat >= 0.2 {
                self.lastHeartbeat = now
                self.sendVolume("gesture.held")
            }
            self.events.stringValue = (self.latest.isEmpty ? "No input yet" : self.latest) +
                "  ·  \(self.trace.count) captured" + (self.traceFull ? " (buffer full)" : "")
        }
        if let timer { RunLoop.main.add(timer, forMode: .common) }
    }

    @objc func toggleInput() {
        if inputStarted {
            stopInput()
        } else {
            switch MK3InputMonitoringAccess.current {
            case .granted:
                finishDesktopHit()
                status.stringValue = "Waiting for MK3…"
                inputNotice.stringValue = ""
                inputStarted = true
                updateDesktopControls()
                hid.start()
            default:
                _ = MK3InputMonitoringAccess.request()
                status.stringValue = "Input Monitoring is off"
                inputNotice.stringValue = "Allow MK3 Live in System Settings › Privacy & Security › Input Monitoring, then reopen the app."
            }
        }
        updateIndicators()
    }

    func stopInput() {
        finishDesktopHit()
        endTouch()
        inputStarted = false
        updateDesktopControls()
        ledQueue.sync { hid.push(frame: .off) }
        hid.stop()
        releaseNotes()
        releasePanels()
        mk3Connected = false
        status.stringValue = "Hardware input is off."
        updateIndicators()
    }

    func send(_ message: [UInt8]) {
        do {
            try midi?.send(message)
            if capturing && message.count == 3 { record("midiSent", Int(message[1]), Int(message[2]), Int(message[0])) }
        } catch { route.stringValue = error.localizedDescription }
    }

    func receiveSnapshot(_ msg: LiveBridge.Message, drums: DrumLayout?, page: ControlPage?) {
        guard let id = msg["session"] as? String, session == id,
              let name = msg["selected"] as? String, let bpm = msg["tempo"] as? Double,
              let playing = msg["playing"] as? Bool else { return }
        let next = msg["generation"] as? Int ?? 0
        if generation != next {
            gesture = nil
            residual = 0
            generation = next
        }
        timing = msg["timing"] as? String ?? ""
        showVersions(script: msg["scriptVersion"] as? String ?? "0.1")
        selectedTrack = name
        tempo = bpm
        livePlaying = playing
        volume = msg["volume"] as? String ?? ""
        volumeValue.stringValue = volume
        nextLayout = drums
        if let page, controls.page != page || controls.waitingForMode { controls.receive(page) }
        applyLayout()
        updateDesktopControls()
        updateLiveFaces()
        updateLEDs()
    }

    private func applyLayout() {
        let notes: [UInt8]
        if controls.page?.mode == "Keys", let keys = controls.page?.notes, keys.count == 16 {
            notes = keys.map { (0...127).contains($0) ? UInt8($0) : 128 }
        } else { notes = nextLayout?.notesInHIDOrder() ?? (0..<16).map(PadBank.note) }
        layoutDeferred = false
        guard nextLayout != layout || notes != bank.notes else { return }
        let rebind = notes != bank.notes || nextLayout?.target != layout?.target
        if rebind && (!bank.held.isEmpty || !peaks.isEmpty) { layoutDeferred = true; return }
        if rebind { lastPad = nil }
        bank.setNotes(notes)
        if nextLayout?.pads.first(where: \.selected)?.note != layout?.pads.first(where: \.selected)?.note {
            lastPad = nil
        }
        layout = nextLayout
    }

    func updateLiveFaces() {
        guard session != nil, !selectedTrack.isEmpty else { return }
        var notes = [String]()
        if let layout, !layout.target.isEmpty || layout.hasRack {
            let pad = layout.hasRack ? lastPad.map { layout.pads[PadBank.printedIndex($0)] }
                ?? layout.pads.first(where: \.selected) ?? layout.pads[0] : nil
            let left = layout.hasRack ? PanelFace.drums(layout) : .track(name: selectedTrack, tempo: tempo)
            let label = layout.record == "finish" ? "Finish" : "Session Record"
            let destination = layout.target.isEmpty ? layout.status : layout.scene.flatMap { $0 > 0 ? $0 : nil }.map { "\(label) · \(layout.target) · Scene \($0)" } ?? ""
            liveFaces = [left, .drumDetail(pad: pad, editTrack: selectedTrack, tempo: tempo,
                                          playing: livePlaying, volume: volume, recordTarget: destination)]
        } else {
            liveFaces = [.track(name: selectedTrack, tempo: tempo), .transport(playing: livePlaying, volume: volume)]
        }
        if let page = controls.page, page.mode != "Drum" {
            if page.mode == "Browser" {
                liveFaces = [.browser(page, detail: false, waveform: nil), .browser(page, detail: true, waveform: controls.waveform)]
            } else { liveFaces = [.controls(page, panel: 0), .controls(page, panel: 1)] }
        }
        if let target = nextLayout?.target, !target.isEmpty && target != selectedTrack { notes.append("Pads play " + target) }
        if let status = nextLayout?.status, !status.isEmpty { notes.append(status) }
        if nextLayout != layout { notes.append("Release the pads to switch bank") }
        liveStatus.stringValue = notes.joined(separator: "  ·  ")
        setVisible(liveStatus, !notes.isEmpty)
        refreshPanels()
    }

    @objc func changeVelocity() {
        for pad in Array(peaks.keys) { finishPeak(pad) }
        velocityMode = VelocityMode(rawValue: velocityChoice.indexOfSelectedItem) ?? .fixed
        updateLEDs()
    }

    private func finishPeak(_ pad: Int) {
        guard let peak = peaks.removeValue(forKey: pad) else { return }
        peak.timer.cancel()
        emitPad(pad, pressure: peak.pressure, shift: false)
    }

    func samplePad(_ pad: Int, pressure: Int) {
        if controls.pad(pad, pressure: pressure) { return }
        let now = DispatchTime.now().uptimeNanoseconds
        if let peak = peaks[pad] {
            if now < peak.deadline && pressure > bank.release {
                peaks[pad]?.pressure = max(pressure, peak.pressure)
                return
            }
            finishPeak(pad)
        }
        let shortcut = shiftHeld && (pad == 12 || pad == 13)
        if velocityMode.windowMS > 0 && pressure >= bank.press && !bank.isDown(pad) && !shortcut {
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: .main)
            timer.setEventHandler { [weak self] in self?.finishPeak(pad) }
            let deadline = now + UInt64(velocityMode.windowMS) * 1_000_000
            peaks[pad] = (pressure, deadline, timer)
            timer.schedule(deadline: DispatchTime(uptimeNanoseconds: deadline), leeway: .nanoseconds(0))
            timer.resume()
            return
        }
        emitPad(pad, pressure: pressure, shift: shiftHeld)
    }

    private func discardPeaks() {
        bank.suppressUntilRelease(Array(peaks.keys))
        for peak in peaks.values { peak.timer.cancel() }
        peaks.removeAll()
    }

    private func emitPad(_ pad: Int, pressure: Int, shift: Bool) {
        let wasHeld = bank.held.contains(pad)
        switch bank.input(pad, pressure: pressure, shift: shift, velocity: velocityMode.velocity(peak: pressure, threshold: bank.press)) {
        case .midi(let message): send(message)
        case .undo: liveAction("edit.undo")
        case .redo: liveAction("edit.redo")
        case nil: break
        }
        let held = bank.held.contains(pad)
        if held != wasHeld {
            if held { lastPad = pad }
            // Apply a deferred note binding before the next strike, including in the same report.
            if layoutDeferred && bank.held.isEmpty && peaks.isEmpty { applyLayout() }
            schedulePadFeedback()
        }
    }

    func schedulePadFeedback() {
        guard !padFeedbackPending else { return }
        padFeedbackPending = true
        RunLoop.main.perform(inModes: [.common]) { [weak self] in
            guard let self else { return }
            self.padFeedbackPending = false
            self.applyLayout()
            self.updateDesktopControls()
            self.updateLiveFaces()
            self.updateLEDs()
        }
    }

    private func liveAction(_ action: String) {
        bridge?.command(action, session: session, fields: [:])
    }

    @objc private func willSleep() {
        if controls.page?.mode != "Drum", session != nil { controls.select("Drum") }
        controls.cancelTouches()
        shiftHeld = false
        endTouch()
        panicNotes()
    }

    @objc func panicNotes() {
        discardPeaks()
        finishDesktopHit()
        for message in bank.releaseAll(waitForRelease: true) { send(message) }
        applyLayout()
        updateDesktopControls()
        updateLiveFaces()
        updateLEDs()
    }

    func updateDesktopControls() {
        hitButton.toolTip = "Send MIDI note \(bank.notes[12]) for 100 ms."
        hitButton.isEnabled = !inputStarted && midi != nil && desktopRelease == nil
        let bound = session != nil && layout == nextLayout
        previousBank.isEnabled = bound && layout?.hasRack == true && bank.held.isEmpty && peaks.isEmpty
        nextBank.isEnabled = previousBank.isEnabled
        setVisible(reference, bound && layout?.canReference == true)
        reference.isEnabled = bank.held.isEmpty && peaks.isEmpty
        sessionRecord.isEnabled = bound && (layout?.record == "start" || layout?.record == "finish")
        let finishing = layout?.record == "finish"
        let action = finishing ? "Finish Recording" : "Session Record"
        sessionRecord.image = NSImage(systemSymbolName: finishing ? "stop.circle.fill" : "record.circle",
                                      accessibilityDescription: action)
        sessionRecord.contentTintColor = finishing ? .systemRed : nil
        if let layout, let scene = layout.scene, scene > 0 {
            sessionRecord.toolTip = "\(action) · \(layout.target) · Scene \(scene)"
        } else { sessionRecord.toolTip = action }
        for button in liveButtons {
            button.isEnabled = !inputStarted && session != nil && generation > 0
        }
        volumeValue.isHidden = session == nil || volume.isEmpty
        controls.chooser.isEnabled = session != nil
    }

    @objc private func hitPad() {
        guard hitButton.isEnabled else { return }
        // HID index 12 is the bottom-left printed pad.
        samplePad(12, pressure: bank.press)
        let release = Timer(timeInterval: 0.1, repeats: false) { [weak self] _ in self?.finishDesktopHit() }
        desktopRelease = release
        RunLoop.main.add(release, forMode: .common)
        updateDesktopControls()
    }

    private func finishDesktopHit() {
        guard let release = desktopRelease else { return }
        release.invalidate()
        desktopRelease = nil
        samplePad(12, pressure: 0)
        updateDesktopControls()
    }

    @objc private func recordSlot() {
        guard sessionRecord.isEnabled, let action = layout?.record else { return }
        drumCommand("drum.record." + action)
    }

    @objc private func bankUp() {
        if nextBank.isEnabled { drumCommand("drum.bank", delta: 1) }
    }

    @objc private func bankDown() {
        if previousBank.isEnabled { drumCommand("drum.bank", delta: -1) }
    }

    private func drumCommand(_ action: String, delta: Int = 0) {
        guard let binding = layout?.generation else { return }
        bridge?.command(action, session: session, fields: ["generation": binding, "delta": delta])
    }

    private func sendTransport(playing: Bool) {
        bridge?.transport(playing ? "transport.play" : "transport.stop", session: session)
    }

    @objc private func playFromDesktop() { sendTransport(playing: true) }
    @objc private func stopFromDesktop() { sendTransport(playing: false) }
    @objc private func lowerVolume() { sendVolume("parameter.nudge", steps: -1) }
    @objc private func raiseVolume() { sendVolume("parameter.nudge", steps: 1) }

    func sendVolume(_ action: String, steps: Int = 0) {
        guard session != nil, generation > 0 else { return }
        bridge?.command(action, session: session, fields: ["target":"volume", "generation":generation,
                                                           "gesture":gesture ?? "", "delta":steps])
    }

    func endTouch() {
        if gesture != nil { sendVolume("gesture.end") }
        gesture = nil
        residual = 0
    }

    func releaseNotes() {
        controls.cancelTouches()
        controls.resetHardwareTouches()
        controls.resetPads()
        shiftHeld = false
        discardPeaks()
        for message in bank.releaseAll() { send(message) }
        applyLayout()
        updateDesktopControls()
        updateLiveFaces()
    }

    func updateLEDs() {
        ledDirty = true
        guard !ledPending, hid.isConnected else { return }
        ledDirty = false
        ledPending = true
        let value = ledFrame()
        ledQueue.async {
            self.hid.push(frame: value)
            DispatchQueue.main.async {
                self.ledPending = false
                if self.ledDirty { self.updateLEDs() }
            }
        }
    }

    func ledFrame() -> MK3LEDFrame {
        var lights = MK3LEDFrame()
        let colors: [String: MK3ColorGroup] = ["empty": .white, "key": .blue, "root": .cyan, "clip": .blue,
                                                      "playing": .green, "record": .red, "queued": .warmYellow]
        let held = bank.held.union(controls.controlPads)
        for i in 0..<16 {
            if controls.playhead == i || held.contains(i) {
                lights.setPad(i, color: .white, brightness: .flash)
            } else if let palette = controls.page?.lights, palette.count == 16 {
                lights.setPad(i, color: colors[palette[i]] ?? .off, brightness: palette[i] == "off" ? .dim : palette[i] == "empty" ? .dimFlash : .bright)
            } else if let layout, layout.hasRack {
                let pad = layout.pads[PadBank.printedIndex(i)]
                lights.setPad(i, color: pad.occupied ? .drumColor(pad.color) : .white,
                              brightness: !pad.occupied || pad.muted ? .dimFlash : .bright)
            } else { lights.setPad(i, color: .blue, brightness: .dimFlash) }
        }
        let mode = controls.page?.mode ?? "Drum"
        for (button, page) in PageControls.modeButtons {
            lights.setWhiteButton(button, brightness: page == mode ? 63 : 12)
        }
        lights.setWhiteButton(.fixedVel, brightness: velocityMode == .fixed ? 63 : 12)
        lights.setWhiteButton(.shift, brightness: shiftHeld ? 63 : 12)
        for (button, down) in [(MK3Button.select, controls.selectHeld), (.swing, controls.swingHeld), (.erase, controls.eraseHeld)] {
            lights.setWhiteButton(button, brightness: down ? 63 : mode == "Step" ? 16 : 0)
        }
        if session != nil {
            lights.setWhiteButton(.play, brightness: livePlaying ? 63 : 16)
            lights.setWhiteButton(.stop, brightness: livePlaying ? 16 : 63)
            lights.setWhiteButton(.tap, brightness: 16)
            let recording = layout?.record == "finish"
            lights.setWhiteButton(.rec, brightness: controls.recordHeld || recording ? 63 :
                                  mode == "Session" || layout?.record == "start" ? 20 : 0)
            let showBank = mode != "Drum" || layout?.hasRack == true
            for button in [MK3Button.arrowLeft, .arrowRight] {
                lights.setWhiteButton(button, brightness: showBank ? 20 : 0)
            }
            let soft: [MK3Button] = [.d1,.d2,.d3,.d4,.d5,.d6,.d7,.d8]
            for (i, button) in soft.enumerated() {
                let page = controls.page
                let enabled: Bool
                switch mode {
                case "Mixer": enabled = i < (page?.rows?.count ?? 0)
                case "Session": enabled = i < (page?.scenes?.count ?? 0) || (i >= 4 && i - 4 < (page?.columns?.count ?? 0))
                case "Browser", "Step": enabled = page?.softKeys?.contains(i) == true
                default: enabled = false
                }
                lights.setWhiteButton(button, brightness: enabled ? 32 : 0)
            }
        }
        return lights
    }

    @objc func claim() {
        displaysWanted = true
        displayNotice.stringValue = ""
        panels.claim()
        updateIndicators()
    }

    @objc func releasePanels() {
        panelReady = false
        displaysWanted = false
        if benchTimer != nil { finishBenchmark(completed: false) }
        panels.release()
        updateIndicators()
    }

    @objc func startBenchmark() {
        guard panelReady, benchTimer == nil else { return }
        transfers = [0, 0]
        panelMode.isEnabled = false
        frameRate.isEnabled = false
        rate.stringValue = "Measuring…"
        benchStart = DispatchTime.now().uptimeNanoseconds
        benchTimer = Timer(timeInterval: 1.0 / [20.0, 25.0, 30.0][frameRate.selectedSegment], repeats: true) { [weak self] _ in
            guard let self else { return }
            if !self.panelReady { self.finishBenchmark(completed: false); return }
            if DispatchTime.now().uptimeNanoseconds - self.benchStart >= 5_000_000_000 {
                self.finishBenchmark(completed: true)
            } else { self.drawTest() }
        }
        if let benchTimer { RunLoop.main.add(benchTimer, forMode: .common) }
    }

    func finishBenchmark(completed: Bool) {
        benchTimer?.invalidate()
        benchTimer = nil
        panelMode.isEnabled = true
        frameRate.isEnabled = true
        rate.stringValue = completed
            ? String(format: "Left %.1f fps  ·  Right %.1f fps", Double(transfers[0])/5, Double(transfers[1])/5)
            : "Measurement interrupted"
        refreshPanels()
    }

    func refreshPanels() {
        guard benchTimer == nil else { return }
        wantedFaces = liveFaces
        renderPanels()
    }

    func renderPanels() {
        guard !renderPending else { return }
        let changed = wantedFaces.indices.filter { !wantedFaces[$0].rendersSame(as: submittedFaces[$0]) }
        guard !changed.isEmpty else { return }
        renderPending = true
        if DispatchTime.now() < nextRender {
            DispatchQueue.main.asyncAfter(deadline: nextRender) {
                self.renderPending = false
                self.renderPanels()
            }
            return
        }
        nextRender = .now() + .milliseconds(33)
        let faces = wantedFaces
        let sendToHardware = panelReady
        for panel in changed {
            submittedFaces[panel] = faces[panel]
            if capturing && sendToHardware { record("frameQueued", panel, 1) }
        }
        renderQueue.async {
            var images = [(Int, CGImage)]()
            for panel in changed {
                let canvas = faces[panel].render(into: self.canvases[panel])
                if let image = canvas.makeImage() { images.append((panel, image)) }
                if sendToHardware {
                    MK3DisplayProtocol.rgb565(from: canvas, into: &self.pixels[panel])
                    self.panels.send(display: panel, pixels565: self.pixels[panel])
                }
            }
            let completed = images
            DispatchQueue.main.async {
                for (panel, image) in completed {
                    self.previews[panel].image = NSImage(cgImage: image, size: NSSize(width: 480, height: 272))
                }
                let finish = {
                    self.renderPending = false
                    self.renderPanels()
                }
                if sendToHardware { self.panels.afterPendingTransfers(finish) }
                else { finish() }
            }
        }
    }

    @objc func drawTest() {
        frame += 1
        let selected = panelMode.selectedSegment
        for panel in wantedFaces.indices where selected == 2 || panel == selected {
            wantedFaces[panel] = .marker(panel: panel, frame: frame)
        }
        renderPanels()
    }

    func record(_ kind: String, _ index: Int, _ value: Int, _ span: Int = 0) {
        latest = "\(kind) \(index) · \(value)"
        guard capturing else { return }
        if trace.count >= 32768 { capturing = false; traceFull = true; captureButton.title = "Start Capture"; return }
        trace.append("\(DispatchTime.now().uptimeNanoseconds)\t\(kind)\t\(index)\t\(value)\t\(span)")
    }

    @objc func toggleCapture() {
        capturing.toggle()
        if capturing { trace.removeAll(keepingCapacity: true); traceFull = false }
        captureButton.title = capturing ? "Stop Capture" : "Start Capture"
    }

    @objc func exportDiagnostics() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MK3 Live diagnostics.json"
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            let report: [String: Any] = ["versions": self.linkVersion.stringValue, "midi": self.route.stringValue,
                "input": self.status.stringValue, "panels": self.screens.stringValue, "rate": self.rate.stringValue,
                "live": self.session == nil ? (self.bridgeError ?? "Waiting for Live") : self.liveStatus.stringValue, "page": self.controls.page?.mode ?? "Drum",
                "commandTimings": self.commandTimings, "lastPanelWriteNs": self.frameTimes,
                "clockOffsetNs": self.controls.clockOffset.map { $0 as Any } ?? NSNull(),
                "timer_ms": self.timing, "captured_samples": self.trace.count, "capture_full": self.traceFull,
                "system": ProcessInfo.processInfo.operatingSystemVersionString]
            do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted,.sortedKeys]).write(to: url, options: .atomic) }
            catch { self.status.stringValue = error.localizedDescription }
        }
    }

    @objc func exportTrace() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "mk3-input.tsv"
        panel.beginSheetModal(for: window) { result in
            guard result == .OK, let url = panel.url else { return }
            let lines = ["uptime_ns\tkind\tindex\tvalue\tspan"] + self.trace
            do { try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8) }
            catch { self.status.stringValue = error.localizedDescription }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ note: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        bridge?.stop()
        timer?.invalidate()
        stopInput()
        midi = nil
        if lockFD >= 0 { close(lockFD) }
    }
}

let app = NSApplication.shared
let host = Host()
app.setActivationPolicy(.regular)
app.delegate = host
app.run()
