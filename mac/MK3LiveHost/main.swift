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
    let liveStatus = NSTextField(wrappingLabelWithString: "Waiting for Live")
    let panels = MK3DisplayEngine()
    var bank = PadBank()
    var midi: PerformancePort?
    let status = NSTextField(wrappingLabelWithString: "Hardware input is off.")
    let screens = NSTextField(wrappingLabelWithString: "Displays released")
    let events = NSTextField(wrappingLabelWithString: "No input")
    let route = NSTextField(wrappingLabelWithString: "")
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
    private(set) lazy var hitButton = NSButton(title: "Hit pad 1", target: self, action: #selector(hitPad))
    private(set) lazy var liveButtons: [NSButton] = [
        NSButton(title: "Play", target: self, action: #selector(playFromDesktop)),
        NSButton(title: "Stop", target: self, action: #selector(stopFromDesktop)),
        NSButton(title: "Volume −", target: self, action: #selector(lowerVolume)),
        NSButton(title: "Volume +", target: self, action: #selector(raiseVolume))
    ]
    private let ledQueue = DispatchQueue(label: "mk3live.led")
    private let renderQueue = DispatchQueue(label: "mk3live.render")
    let previews = [NSImageView(), NSImageView()]
    var liveFaces: [PanelFace] = [.waiting("Waiting for Live"), .waiting("Waiting for Live")]
    var wantedFaces: [PanelFace] = []
    var submittedFaces: [PanelFace?] = [nil, nil]
    var renderPending = false
    let panelMode = NSSegmentedControl(labels: ["Left", "Right", "Both"], trackingMode: .selectOne, target: nil, action: nil)
    let rate = NSTextField(labelWithString: "USB frame rate · idle")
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
            route.stringValue = "MK3 Performance · MIDI channel 1 · ID \(midi!.uniqueID)"
        } catch { route.stringValue = error.localizedDescription }
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                      appropriateFor: nil, create: true)
            let server = try LiveBridge(keyURL: support.appendingPathComponent("MK3Live/bridge.key"))
            server.onSession = { [weak self] id in
                guard let self else { return }
                self.gesture = nil
                self.generation = 0
                self.residual = 0
                self.session = id
                self.livePlaying = false
                self.liveStatus.stringValue = id == nil ? "Waiting for Live" : "Live connected"
                self.liveFaces = Array(repeating: .waiting(id == nil ? "Waiting for Live" : "Waiting for state"), count: 2)
                self.updateDesktopControls()
                self.updateLEDs()
                self.refreshPanels()
            }
            server.onSnapshot = { [weak self] msg in self?.receiveSnapshot(msg) }
            server.onError = { [weak self] message in self?.liveStatus.stringValue = message }
            try server.start()
            bridge = server
        } catch { liveStatus.stringValue = error.localizedDescription }
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        let previewRow = NSStackView(views: previews)
        previewRow.spacing = 10
        for (panel, preview) in previews.enumerated() {
            preview.imageScaling = .scaleProportionallyUpOrDown
            preview.setAccessibilityLabel(panel == 0 ? "Left MK3 panel" : "Right MK3 panel")
            NSLayoutConstraint.activate([preview.widthAnchor.constraint(equalToConstant: 280),
                                         preview.heightAnchor.constraint(equalToConstant: 159)])
        }
        stack.addArrangedSubview(previewRow)
        for view in [route, liveStatus, status, screens, events] { stack.addArrangedSubview(view) }
        hitButton.toolTip = "Send MIDI note 36 at velocity 100 for 100 ms."
        stack.addArrangedSubview(NSStackView(views: [hitButton] + liveButtons))
        updateDesktopControls()
        panelMode.selectedSegment = 2
        stack.addArrangedSubview(panelMode)
        stack.addArrangedSubview(rate)
        for (name, action) in [("Start / stop MK3 input", #selector(toggleInput)),
                               ("Claim displays", #selector(claim)), ("Release displays", #selector(releasePanels)),
                               ("Send next panel test frame", #selector(drawTest)),
                               ("Measure 5 seconds at 30 requested fps", #selector(startBenchmark)),
                               ("Start / stop input capture", #selector(toggleCapture)),
                               ("Export captured TSV", #selector(exportTrace))] {
            stack.addArrangedSubview(NSButton(title: name, target: self, action: action))
        }
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 720),
                          styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
        window.title = "Maschine Live · Hardware Bench"
        let content = window.contentView!
        content.addSubview(stack)
        stack.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
                                     stack.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
                                     stack.topAnchor.constraint(equalTo: content.topAnchor, constant: 18)])
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        refreshPanels()
        hid.onPadSample = { [weak self] pad, pressure in
            guard let self else { return }
            self.record("pad", pad, pressure)
            self.samplePad(pad, pressure: pressure)
        }
        hid.onKnobDelta = { [weak self] i, delta, span in
            guard let self else { return }
            self.record("knob", i, delta, span)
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
            case .encoder(let step): self?.record("encoder", 0, step)
            case .strip(let position): self?.record("strip", 0, position ?? -1)
            default: break
            }
        }
        hid.onConnected = { [weak self] connected in
            guard let self else { return }
            self.status.stringValue = connected ? "MK3 connected" : "MK3 disconnected"
            if connected { self.updateLEDs() } else { self.endTouch(); self.releaseNotes(); self.releasePanels() }
        }
        panels.onFrameWritten = { [weak self] panel, time in
            guard let self, self.benchTimer != nil, time >= self.benchStart,
                  time - self.benchStart < 5_000_000_000 else { return }
            self.transfers[panel] += 1
        }
        panels.onStatus = { [weak self] state in
            guard let self else { return }
            self.panelReady = state == .connected
            self.screens.stringValue = "Displays · \(state)"
            if self.panelReady {
                self.submittedFaces = [nil, nil]
                self.renderPanels()
            } else if self.benchTimer != nil {
                self.finishBenchmark(completed: false)
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if self.gesture != nil, now - self.lastHeartbeat >= 0.2 {
                self.lastHeartbeat = now
                self.sendVolume("gesture.held")
            }
            self.events.stringValue = "\(self.latest)   ·   \(self.trace.count) captured\(self.traceFull ? " (full)" : "")"
        }
    }

    @objc func toggleInput() {
        if inputStarted {
            stopInput()
        } else {
            switch MK3InputMonitoringAccess.current {
            case .granted:
                finishDesktopHit()
                status.stringValue = "Waiting for MK3…"
                inputStarted = true
                updateDesktopControls()
                hid.start()
            default:
                _ = MK3InputMonitoringAccess.request()
                status.stringValue = "Enable Input Monitoring for MK3 Live in System Settings, then reopen the app."
            }
        }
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
        status.stringValue = "Hardware input is off."
    }

    func send(_ message: [UInt8]) {
        do { try midi?.send(message) } catch { route.stringValue = error.localizedDescription }
    }

    func receiveSnapshot(_ msg: LiveBridge.Message) {
        guard let id = msg["session"] as? String, session == id,
              let name = msg["selected"] as? String, let bpm = msg["tempo"] as? Double,
              let playing = msg["playing"] as? Bool else { return }
        let next = msg["generation"] as? Int ?? 0
        if generation != next {
            gesture = nil
            residual = 0
            generation = next
        }
        let volume = msg["volume"] as? String ?? ""
        liveFaces = [.track(name: name, tempo: bpm), .transport(playing: playing, volume: volume)]
        livePlaying = playing
        liveStatus.stringValue = String(format: "%@ · %.1f BPM · %@", name, bpm, playing ? "Playing" : "Stopped")
        updateDesktopControls()
        updateLEDs()
        refreshPanels()
    }

    private func samplePad(_ pad: Int, pressure: Int) {
        if let note = bank.sample(pad, pressure: pressure) {
            send(note)
            updateLEDs()
        }
    }

    func updateDesktopControls() {
        hitButton.isEnabled = !inputStarted && midi != nil && desktopRelease == nil
        for button in liveButtons {
            button.isEnabled = !inputStarted && session != nil && generation > 0
        }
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
        for message in bank.releaseAll() { send(message) }
    }

    func updateLEDs() {
        ledDirty = true
        guard !ledPending, hid.isConnected else { return }
        ledDirty = false
        ledPending = true
        var lights = MK3LEDFrame()
        for i in 0..<16 {
            lights.setPad(i, color: bank.held.contains(i) ? .white : .blue, brightness: bank.held.contains(i) ? .flash : .dimFlash)
        }
        lights.setWhiteButton(.play, brightness: livePlaying ? 63 : 0)
        let value = lights
        ledQueue.async {
            self.hid.push(frame: value)
            DispatchQueue.main.async {
                self.ledPending = false
                if self.ledDirty { self.updateLEDs() }
            }
        }
    }

    @objc func claim() { panels.claim() }
    @objc func releasePanels() {
        panelReady = false
        if benchTimer != nil { finishBenchmark(completed: false) }
        panels.release()
    }

    @objc func startBenchmark() {
        guard panelReady, benchTimer == nil else { return }
        transfers = [0, 0]
        panelMode.isEnabled = false
        rate.stringValue = "Measuring completed USB writes…"
        benchStart = DispatchTime.now().uptimeNanoseconds
        benchTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            guard let self else { return }
            if !self.panelReady { self.finishBenchmark(completed: false); return }
            if DispatchTime.now().uptimeNanoseconds - self.benchStart >= 5_000_000_000 {
                self.finishBenchmark(completed: true)
            } else { self.drawTest() }
        }
    }

    func finishBenchmark(completed: Bool) {
        benchTimer?.invalidate()
        benchTimer = nil
        panelMode.isEnabled = true
        rate.stringValue = completed
            ? String(format: "USB frames/s over 5 s · left %.1f · right %.1f", Double(transfers[0])/5, Double(transfers[1])/5)
            : "Display measurement interrupted"
        refreshPanels()
    }

    func refreshPanels() {
        guard benchTimer == nil else { return }
        wantedFaces = liveFaces
        renderPanels()
    }

    func renderPanels() {
        guard !renderPending else { return }
        let changed = wantedFaces.indices.filter { submittedFaces[$0] != wantedFaces[$0] }
        guard !changed.isEmpty else { return }
        renderPending = true
        let faces = wantedFaces
        let sendToHardware = panelReady
        for panel in changed { submittedFaces[panel] = faces[panel] }
        renderQueue.async {
            var images = [(Int, CGImage)]()
            for panel in changed {
                let canvas = faces[panel].render()
                if let image = canvas.makeImage() { images.append((panel, image)) }
                if sendToHardware {
                    self.panels.send(display: panel, pixels565: MK3DisplayProtocol.rgb565(from: canvas))
                }
            }
            let completed = images
            DispatchQueue.main.async {
                for (panel, image) in completed {
                    self.previews[panel].image = NSImage(cgImage: image, size: NSSize(width: 480, height: 272))
                }
                self.renderPending = false
                self.renderPanels()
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
        if trace.count >= 32768 { capturing = false; traceFull = true; return }
        trace.append("\(DispatchTime.now().uptimeNanoseconds)\t\(kind)\t\(index)\t\(value)\t\(span)")
    }

    @objc func toggleCapture() {
        capturing.toggle()
        if capturing { trace.removeAll(keepingCapacity: true); traceFull = false }
        latest = capturing ? "Capturing" : "Capture stopped"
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
