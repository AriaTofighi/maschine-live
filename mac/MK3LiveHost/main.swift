import MK3Paths
import AppKit
import PanelKit
import ControlLink
import MK3Kit
import PadKit
import PerformanceMIDI

final class Host: NSObject, NSApplicationDelegate {
    let input = HardwareInput()
    private let hardwarePresence = HardwarePresence()
    var hid: MK3HIDEngine { input.hid }
    let performance = PerformancePads()
    let noteRepeater = NoteRepeater()
    let pigments = PigmentsLibrary()
    var bank: PadBank { performance.snapshot }
    let captureSaveStatus = Text.caption()
    lazy var inputTrace = InputTrace { [weak self] result in
        DispatchQueue.main.async {
            switch result {
            case .success(let file):
                self?.captureSaveStatus.stringValue = "Saved to MK3Live/Captures"
                self?.captureSaveStatus.toolTip = file.path
                self?.device.readCaptures(afterSaving: file)
            case .failure(let error):
                self?.captureSaveStatus.stringValue = "Save failed. Use Export TSV… to keep this capture."
                self?.captureSaveStatus.toolTip = error.localizedDescription
                self?.device.captureSaveFailed(error)
            }
        }
    }
    lazy var device = DeviceSurface(host: self)
    private lazy var verification = LiveVerificationLog()
    private(set) var verifiedChecks = [LiveCheck]()
    private(set) var verificationError: Error?
    var bridge: LiveBridge?
    var liveBenchmark: LiveBenchmark?
    private var activity: NSObjectProtocol?
    private var live = LiveSessionState()
    var session: String? { didSet { updateActivity() } }
    var livePlaying: Bool { get { live.livePlaying } set { live.livePlaying = newValue } }
    var generation: Int { get { live.generation } set { live.generation = newValue } }
    var gesture: String? { didSet { volumeRenewal.active = gesture != nil } }
    private lazy var volumeRenewal = MainLoopTimer(every: 0.2) { [weak self] in self?.sendVolume("gesture.held") }
    let liveStatus = Text.label("", size: 12, color: Theme.secondaryText)
    let panels = MK3DisplayEngine()
    let velocityChoice = NSPopUpButton()
    var mk3Connected = false
    var displaysWanted = false
    var bridgeError: String?
    let livePill = StatusPill("Live")
    var noticeBar: NSView?
    var settingsButton: NSButton?
    lazy var checkButton = toolbarButton("checkmark.seal", "Check Controls", #selector(toggleChecking))
    lazy var sizeButton = toolbarButton("arrow.down.right.and.arrow.up.left", "Show Displays Only", #selector(toggleCollapsed))
    private func toolbarButton(_ symbol: String, _ title: String, _ action: Selector) -> NSButton {
        let button = Controls.symbol(symbol, title: title, target: self, action: action)
        button.bezelStyle = .toolbar
        button.widthAnchor.constraint(equalToConstant: 34).isActive = true
        return button
    }
    let mk3Pill = StatusPill("MK3", capsule: false)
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
    var padPreferences = PadPreferences()
    var padDefaults: UserDefaults?
    var padSettings: PadSettings?
    var velocityMode: VelocityMode { padPreferences.mode }
    var padResponse: PadResponse { padPreferences.response }
    private enum ModifierPress { case idle, pending, used }
    private var fixedPress = ModifierPress.idle
    private var settingsPress = ModifierPress.idle
    private var settingsTouches = Set<Int>()
    private var settingsTurns = [StepAccumulator(), StepAccumulator()]
    var captureVelocity: Int { levelNote == nil ? velocityMode.rawValue : 5 }
    private(set) var levelNote: UInt8? {
        didSet {
            guard oldValue != levelNote else { return }
            performance.setLevelNote(levelNote)
            inputTrace.record(.velocityMode, 0, captureVelocity, captureOnly: true)
        }
    }
    func exitLevels() { levelNote = nil }
    private var peakingPads = Set<Int>()
    let trackMove = TrackMove()
    lazy var controls = PageControls(host: self)
    var shiftHeld = false {
        didSet {
            performance.setShift(shiftHeld)
            if oldValue != shiftHeld { shiftChanged() }
        }
    }
    private var shiftLegendTimer: Timer?
    private var shiftUsed = false
    private var layout: DrumLayout?
    private static let hardwareEchoWindowNS: UInt64 = 300_000_000
    var volume: String { get { live.volume } set { live.volume = newValue } }
    var tracks: [TrackStrip] { get { live.tracks } set { live.tracks = newValue } }
    var activePadMode: String { get { live.activePadMode } set { live.activePadMode = newValue } }
    var metronome: Bool { get { live.metronome } set { live.metronome = newValue } }
    var autoArm: Bool { get { live.autoArm } set { live.autoArm = newValue } }
    var sessionRecordOn: Bool { get { live.sessionRecordOn } set { live.sessionRecordOn = newValue } }
    var arrangementRecordOn: Bool { get { live.arrangementRecordOn } set { live.arrangementRecordOn = newValue } }
    var looping: Bool { get { live.looping } set { live.looping = newValue } }
    var deviceLocked: Bool { get { live.deviceLocked } set { live.deviceLocked = newValue } }
    var follow: Bool { get { live.follow } set { live.follow = newValue } }
    var showClipOnDrum = true
    // Playheads move at the displays' 60 Hz; each step redraws only its affected strips or cells.
    private lazy var timeline = MainLoopTimer(every: 1/60, tolerance: 0) { [weak self] in self?.advanceTimeline() }
    var clipView: ClipViewData? { get { live.clipView } set { live.clipView = newValue } }
    var arranger: Bool { get { live.arranger } set { live.arranger = newValue } }
    var backToArranger: Bool { get { live.backToArranger } set { live.backToArranger = newValue } }
    var punchIn: Bool { get { live.punchIn } set { live.punchIn = newValue } }
    var punchOut: Bool { get { live.punchOut } set { live.punchOut = newValue } }
    var canCaptureMidi: Bool { get { live.canCaptureMidi } set { live.canCaptureMidi = newValue } }
    var reEnableAuto: Bool { get { live.reEnableAuto } set { live.reEnableAuto = newValue } }
    var lastArrangeCues: [ArrangeData.Cue] { get { live.lastArrangeCues } set { live.lastArrangeCues = newValue } }
    /// The Pigments sound-design editor behind the Device page and the Sound Knobs. Macro names come from its state by id.
    let pigmentsEditor = PigmentsEditor()
    /// The same editor for Live's own synths (Wavetable, Drift, …) and the New synth menu (SHIFT + PLUG-IN).
    let nativeEditor = NativeSynthEditor()
    private var editors: [SoundEditor] { [pigmentsEditor, nativeEditor] }
    /// The Device page's sound editor, while one is active; the New synth menu takes over every page while it's open.
    var activeEditor: SoundEditor? {
        if nativeEditor.launcherOpen { return nativeEditor }
        guard controls.page?.pageMode == .device else { return nil }
        if pigmentsEditor.isActive { return pigmentsEditor }
        if nativeEditor.isActive { return nativeEditor }
        return nil
    }
    private var pigmentsLoadToken = 0
    var canMakePlayable: Bool { get { live.canMakePlayable } set { live.canMakePlayable = newValue } }
    var looper: LoopSettings { get { live.looper } set { live.looper = newValue } }
    var sound: ControlPage? { get { live.sound } set { live.sound = newValue } }
    private var drumFocus: DispatchWorkItem?
    /// Redraws the count-in on the next beat, or clears the Recording cue when it expires.
    private var takeTick: DispatchWorkItem?
    var take: Take? { get { live.take } set { live.take = newValue } }
    /// Shown on the right display's bottom line for a moment after an action.
    private let notification = FlashMessage()
    var toast: String? { notification.current(at: Date())?.0 }
    var midi: PerformancePort? {
        didSet {
            performance.setPort(midi)
            noteRepeater.setPort(midi)
        }
    }
    let status = NSTextField(labelWithString: "Hardware input is off.")
    let screens = NSTextField(labelWithString: "Displays · off")
    let events = Text.caption("No input yet")
    let linkVersion = Text.caption()
    var timing: String { live.timing }
    private var commandTimings = [LiveBridge.Message]()
    private var frameTimes = [UInt64](repeating: 0, count: 2)
    let route = Text.label("", size: 11, color: Theme.tertiaryText)
    var window: NSWindow!
    var frame = 0
    var inputStarted = false { didSet { updateActivity() } }
    var panelReady = false
    private lazy var diagnostics = MainLoopTimer(every: 0.1) { [weak self] in
        guard let self, let (sample, count, full) = self.inputTrace.takeStatus() else { return }
        let label = sample.map { "\($0.kind) \($0.index) · \($0.value)" } ?? "No input yet"
        self.events.stringValue = label + "  ·  \(count) captured" + (full ? " (buffer full)" : "")
        if full { self.captureButton.title = "Start Capture" }
    }
    private var desktopRelease: Timer?
    var canHitPad: Bool { !inputStarted && midi != nil && desktopRelease == nil }
    private(set) lazy var liveButtons: [NSButton] = [
        Controls.symbol("play.fill", title: "Play", target: self, action: #selector(playFromDesktop)),
        Controls.symbol("stop.fill", title: "Stop", target: self, action: #selector(stopFromDesktop)),
        Controls.symbol("minus", title: "Volume −", target: self, action: #selector(lowerVolume), size: .regular),
        Controls.symbol("plus", title: "Volume +", target: self, action: #selector(raiseVolume), size: .regular)
    ]
    lazy var sessionRecord = Controls.symbol("record.circle", title: "Session Record", target: self, action: #selector(recordSlot))
    lazy var previousBank = Controls.symbol("chevron.left", title: "Previous bank", target: self, action: #selector(bankDown), size: .regular)
    lazy var reference = Controls.push("Use Selected Rack", target: self, action: #selector(useReference))
    lazy var makePlayableButton: NSButton = {
        let button = Controls.push("Make Playable", target: self, action: #selector(makePlayable))
        button.toolTip = "Route MK3 Performance to the selected track, set Monitor to Auto and arm it"
        return button
    }()
    @objc func makePlayable() { liveAction("track.make_playable") }

    /// Show a short message on the MK3's right display, then return to the usual status line.
    func showToast(_ message: String, seconds: TimeInterval = 2.5) {
        notification.show(message, seconds: seconds, now: Date(), schedule: { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        }) { [weak self] in self?.updateLiveFaces() }
        updateLiveFaces()
    }

    /// Live hasn't indexed a freshly exported preset yet: try again for about three seconds.
    func handleResult(_ result: CommandResult) {
        if result.action == "track.move_prepare" || result.action == "track.move_verify" {
            trackMove.receive(self, result)
            return
        }
        if result.action == "page.mode", !result.ok { controls.modeRejected(result.fields) }
        if let editor = editors.first(where: { result.action.hasPrefix($0.commandPrefix) }) {
            editor.commandResult(result)
            if !result.ok, let message = result.message, !message.isEmpty { showToast(message) }
            updateLiveFaces()
            updateLEDs()
            return
        }
        if result.retry, result.action == "browser.load_file" {
            let token = result.fields["loadToken"] as? Int
            if let token, token != pigmentsLoadToken { return }
            let targetTrack = result.fields["targetTrack"] as? String
            if let targetTrack, !targetTrack.isEmpty, live.selectedTrack != targetTrack {
                pigments.status = "Track changed · load cancelled"
                showToast(pigments.status)
                return
            }
            let attempt = (result.fields["attempt"] as? Int ?? 0) + 1
            if attempt <= 8, let parts = result.fields["parts"] as? [String] {
                if attempt == 1, let message = result.message { showToast(message, seconds: 3.5) }
                let expectedSession = session
                let expectedToken = token ?? pigmentsLoadToken
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                    guard let self, self.session == expectedSession, self.pigmentsLoadToken == expectedToken else { return }
                    if let targetTrack, !targetTrack.isEmpty, self.live.selectedTrack != targetTrack {
                        self.pigments.status = "Track changed · load cancelled"
                        self.showToast(self.pigments.status)
                        return
                    }
                    var fields: [String: Any] = ["parts": parts, "attempt": attempt, "loadToken": expectedToken]
                    if let targetTrack, !targetTrack.isEmpty { fields["targetTrack"] = targetTrack }
                    if let replaceId = result.fields["replaceId"] as? String { fields["replaceId"] = replaceId }
                    if let rackName = result.fields["rackName"] as? String { fields["rackName"] = rackName }
                    self.bridge?.command("browser.load_file", session: self.session, fields: fields)
                }
                return
            }
            pigments.status = "Live didn’t index the preset. Try again."
            showToast(pigments.status)
            return
        }
        if result.action == "browser.load_file" {
            let status = result.message ?? (result.ok ? "Loaded" : "Couldn’t load preset")
            pigments.status = status
            showToast(status)
            return
        }
        if let message = result.message, !message.isEmpty { showToast(message) }
    }
    @objc private func useReference() { drumCommand("drum.reference") }
    lazy var nextBank = Controls.symbol("chevron.right", title: "Next bank", target: self, action: #selector(bankUp), size: .regular)
    lazy var panicButton = Controls.push("Panic", target: self, action: #selector(panicNotes))
    private let recordStartImage = NSImage(systemSymbolName: "record.circle", accessibilityDescription: "Session Record")
    private let recordStopImage = NSImage(systemSymbolName: "stop.circle.fill", accessibilityDescription: "Finish Recording")
    private let ledQueue = DispatchQueue(label: "mk3live.led", qos: .userInteractive)
    private let renderQueue = DispatchQueue(label: "mk3live.render", qos: .userInitiated)
    private var waitingTick: DispatchWorkItem?
    var liveFaces: [PanelFace] = [.waiting("Waiting for Live", frame: 0), .waiting("Waiting for Live", frame: 0)]
    var wantedFaces: [PanelFace] = []
    var submittedFaces: [PanelFace?] = [nil, nil]
    private lazy var canvases = (0..<2).map { _ in MK3DisplayProtocol.makeCanvas(antialias: true) }
    private var pixels = (0..<2).map { _ in [UInt8](repeating: 0, count: MK3DisplayProtocol.payloadBytes) }
    private var pixelsValid = [false, false] // renderQueue only
    private var nextRender = DispatchTime.now()
    private var drawnFaces: [PanelFace?] = [nil, nil] // renderQueue only
    private var urgentRender = false
    private var scheduledRender: DispatchWorkItem?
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

    private func updateActivity() {
        if inputStarted || session != nil {
            if activity == nil {
                activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical],
                                                                 reason: "Maschine MK3 live controller")
            }
        } else if let activity {
            ProcessInfo.processInfo.endActivity(activity)
            self.activity = nil
        }
    }

    func beginSession(_ id: String?) {
        if session != nil {
            panicNotes()
            controls.resetPads()
        }
        noteRepeater.resetSession()
        controls.reset()
        gesture = nil
        levelNote = nil
        fixedPress = .idle
        settingsPress = .idle
        settingsTouches.removeAll()
        live = LiveSessionState()
        volumeValue.stringValue = volume
        session = id
        takeTick?.cancel()
        takeTick = nil
        device.setPadLabels([])
        pigmentsEditor.reset()
        nativeEditor.reset()
        pigmentsLoadToken += 1
        notification.clear()
        drumFocus?.cancel()
        drumFocus = nil
        shiftLegendTimer?.invalidate()
        shiftLegendTimer = nil
        applyLayout()
        bridgeError = nil
        showVersions(script: nil)
        liveStatus.stringValue = ""
        liveFaces = Array(repeating: id == nil ? .waiting("Waiting for Live", frame: 0) : .waiting("Waiting for state"), count: 2)
        updateDesktopControls()
        updateIndicators()
        updateLEDs()
        refreshPanels()
    }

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
        restorePadSettings(.standard)
        connectBridge()
        configureVerification()
        buildInterface()
        configureEditors()
        configureObservers()
        configurePerformance()
        configureInput()
        configureDisplays()
        if liveBenchmark?.hardware != false { startHardwareMonitoring() }
    }

    private func connectBridge() {
        do {
            let server = try LiveBridge(keyURL: MK3Paths.support.appendingPathComponent("bridge.key"))
            server.onSession = { [weak self] id in self?.beginSession(id) }
            liveBenchmark = LiveBenchmark(host: self)
            if liveBenchmark != nil {
                server.onPublication = { [weak self] start, ns, state in
                    self?.liveBenchmark?.published(ns, listener: start, state: state)
                }
            }
            server.onTiming = { [weak self] trace in
                guard let self else { return }
                self.liveBenchmark?.result(trace)
                if self.commandTimings.count == 256 { self.commandTimings.removeFirst() }
                self.commandTimings.append(trace)
                if let check = LiveCheck.acknowledged(trace) {
                    self.recordLiveCheck(check.control, page: check.page, action: check.action)
                }
            }
            server.onResult = { [weak self] result in self?.handleResult(result) }
            server.onClockOffset = { [weak self] offset in self?.controls.clockOffset = offset }
            server.onUpdate = { [weak self] id, state, changed in self?.receiveSnapshot(id, state: state, changed: changed) }
            server.onMeter = { [weak self] id, generation, levels in
                self?.receiveMeters(id, generation: generation, levels: levels)
            }
            server.onError = { [weak self] message in
                self?.bridgeError = message
                self?.updateIndicators()
            }
            try server.start()
            bridge = server
        } catch { bridgeError = error.localizedDescription }
    }

    private func configureVerification() {
        verification.onUpdate = { [weak self] result in
            guard let self else { return }
            do {
                self.verifiedChecks = try result.get()
                self.verificationError = nil
                if self.device.checking { self.device.refresh() }
            } catch {
                self.verificationError = error
                self.captureSaveStatus.stringValue = "Live verification unavailable: " + error.localizedDescription
                self.device.showError(error)
            }
        }
    }

    private func configureEditors() {
        pigmentsEditor.backend = pigments
        pigmentsEditor.libraryRoot = abletonUserLibraryURL
        for editor in editors {
            editor.send = { [weak self] action, fields in
                guard let self else { return }
                self.bridge?.command(action, session: self.session, fields: fields)
            }
            editor.onChange = { [weak self] in self?.controls.editorChanged() }
        }
        pigmentsEditor.askName = { [weak self] suggested, answer in
            self?.askPatchName(suggested: suggested, answer: answer) ?? answer(nil)
        }
        pigments.onStateIndexReady = { [weak self] in self?.pigmentsEditor.stateIndexBecameReady() }
        nativeEditor.askName = { [weak self] suggested, answer in
            self?.askPatchName(suggested: suggested, title: "Save synth patch",
                               detail: "Saved to MK3Live › Native in Application Support. SHIFT + PLUG-IN loads it. "
                                   + "A patch with the same name is replaced.", answer: answer) ?? answer(nil)
        }
        nativeEditor.showDevicePage = { [weak self] in self?.controls.showPage(.device) }
        nativeEditor.openBrowser = { [weak self] kind in
            guard let self else { return }
            self.controls.showPage(.browser)
            self.showToast("Pick a \(kind) preset in the Browser")
        }
        if pigments.isAvailable { pigments.prewarmIndex() }
        pigments.onChange = { [weak self] in
            self?.updateLiveFaces()
            self?.updateLEDs()
        }
        pigments.onPreviewFile = { [weak self] path in
            self?.controls.selectWaveformFile(path)
        }
    }

    private func configureObservers() {
        NotificationCenter.default.addObserver(self, selector: #selector(previewVisibilityChanged(_:)),
            name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        refreshPanels()
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(willSleep),
            name: NSWorkspace.willSleepNotification, object: nil)
    }

    private func configurePerformance() {
        performance.onTouchDown = { [weak self] pad in
            DispatchQueue.main.async {
                guard let self else { return }
                self.recordHardwarePadFocus(pad)
                self.peakingPads.insert(pad)
                self.flushPadFeedback(urgent: true)
            }
        }
        performance.onTouchCancelled = { [weak self] pad in
            DispatchQueue.main.async {
                guard let self else { return }
                if self.peakingPads.remove(pad) != nil {
                    self.updateLEDs()
                }
            }
        }
        performance.onEdge = { [weak self] pad, held in
            DispatchQueue.main.async {
                guard let self else { return }
                self.peakingPads.remove(pad)
                // Do not overwrite `live.lastPad` here: `onTouchDown` already set focus in exact press order,
                // so an earlier pad whose peak timer finishes later cannot revert focus backward.
                self.flushPadFeedback(urgent: held)
            }
        }
        performance.onSend = { [inputTrace] message, pad in
            inputTrace.record(.midiSent, Int(message[1]), Int(message[2]), Int(message[0]), captureOnly: true)
            if let pad { inputTrace.record(.padMidiSent, pad, Int(message[1]), Int(message[0]), captureOnly: true) }
        }
        performance.onShortcutEdge = { [weak self] in
            DispatchQueue.main.async { self?.updateLEDs() }
        }
        performance.onShortcut = { [weak self] event, pad in
            DispatchQueue.main.async {
                guard let self else { return }
                guard case let .shortcut(shortcut) = event else { return }
                let (action, fields) = shortcut.command
                if let pad { self.fromHardware(.pad(pad)) { self.liveAction(action, fields: fields) } }
                else { self.noteShiftUse(); self.liveAction(action, fields: fields) }
            }
        }
        performance.onError = { [weak self] error in
            DispatchQueue.main.async { self?.route.stringValue = error.localizedDescription }
        }
    }

    private func configureInput() {
        hid.onPadRawSample = { [weak self] pad, pressure, flags in
            guard let self else { return }
            self.inputTrace.record(.pad, pad, pressure, flags)
            let delivered = self.input.deliverPerformance {
                self.performance.sample(pad, pressure: pressure, flags: flags, hardware: true)
            }
            if !delivered {
                self.input.deliverControl {
                    self.fromHardware(.pad(pad)) { self.samplePad(pad, pressure: pressure, flags: flags, hardware: true) }
                }
            }
        }
        hid.onKnobDelta = { [weak self] i, delta, span in
            guard let self else { return }
            self.inputTrace.record(.knob, i, delta, span)
            self.input.deliverControl(affectsPads: false) {
                self.device.turn(.knob(i), delta: delta, span: span)
                self.fromHardware(.knob(i)) { self.turnKnob(i, delta: delta, span: span) }
            }
        }
        hid.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case .button(let button, let down):
                self.inputTrace.record(.button, button.rawValue, down ? 1 : 0)
                self.input.deliverControl {
                    self.device.press(.button(button), down: down)
                    self.fromHardware(.button(button)) { self.handleButton(button, down: down) }
                }
            case .encoder(let step):
                self.inputTrace.record(.encoder, 0, step)
                self.input.deliverControl(affectsPads: false) {
                    self.device.turn(.encoder, delta: step, span: 20)
                    self.fromHardware(.encoder) { self.controls.axis(step) }
                }
            case .strip(let position):
                self.inputTrace.record(.strip, 0, position ?? -1)
                self.input.deliverControl(affectsPads: false) {
                    self.fromHardware(.strip) { self.controls.strip(position) }
                }
            default: break
            }
        }
        hid.onConnected = { [weak self] connected in
            guard let self else { return }
            self.input.deliverControl { self.connectionChanged(connected) }
        }
    }

    private func configureDisplays() {
        panels.onFrameWritten = { [weak self] panel, time in
            guard let self else { return }
            self.frameTimes[panel] = time
            self.inputTrace.record(.frameWritten, panel, 1, captureOnly: true)
            guard self.benchTimer != nil, time >= self.benchStart,
                  time - self.benchStart < 5_000_000_000 else { return }
            self.transfers[panel] += 1
        }
        panels.autoRetryInterval = 3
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
            } else {
                self.renderPanels()
            }
        }
    }

    func startHardwareMonitoring() {
        hardwarePresence.start { [weak self] present in
            guard let self else { return }
            if present {
                if !self.inputStarted { self.toggleInput() }
                if !self.displaysWanted { self.claim() }
            } else if self.inputStarted || self.displaysWanted {
                self.stopInput()
            }
        }
    }

    private func fromHardware(_ control: HardwareControl, _ body: () -> Void) {
        switch control {
        case .button: break // handleButton covers both HID and the Mac faceplate.
        default: noteShiftUse()
        }
        let page = (shiftHeld ? "Shift + " : "") + (controls.page?.mode ?? "Drum")
        LiveBridge.$hardwareOrigin.withValue(["control": control.key, "page": page], operation: body)
    }

    /// Holding SHIFT alone for a moment shows what every button does on this page. Using any
    /// other control while SHIFT is down means a SHIFT combination, so the legend gets out of the way.
    private func shiftChanged() {
        device.setShiftHighlight(shiftHeld)
        if activeEditor?.modAssignActive == true { updateLiveFaces(); updateLEDs() }
        shiftLegendTimer?.invalidate()
        shiftLegendTimer = nil
        if shiftHeld {
            // SHIFT adjusts the loop in beats. Keep the menu visible while preparing a turn.
            if controls.pinnedMenu != nil { return }
            shiftUsed = false
            let timer = Timer(timeInterval: 0.25, repeats: false) { [weak self] _ in
                guard let self, self.shiftHeld, !self.shiftUsed, self.activeEditor?.modAssignActive != true else { return }
                self.controls.legend = ButtonGuide.legend(page: self.guidePage, arranger: self.arranger)
                self.updateLiveFaces()
            }
            RunLoop.main.add(timer, forMode: .common)
            shiftLegendTimer = timer
        } else {
            hideLegend()
        }
    }

    private func noteShiftUse() {
        guard shiftHeld else { return }
        shiftUsed = true
        shiftLegendTimer?.invalidate()
        shiftLegendTimer = nil
        hideLegend()
    }

    private func hideLegend() {
        guard controls.legend != nil else { return }
        controls.legend = nil
        updateLiveFaces()
    }

    func recordLiveCheck(_ key: String, page: String, action: String, observed: Bool = false) {
        verification.record(control: key, page: page, action: action, observed: observed)
    }

    func turnKnob(_ i: Int, delta: Int, span: Int) {
        if settingsPress != .idle || settingsTouches.contains(i) {
            guard settingsPress != .idle else { return }
            if delta != 0 { settingsPress = .used }
            guard settingsTurns.indices.contains(i) else { return }
            let step = settingsTurns[i].turn(delta, span: span, threshold: i == 0 ? 1 : 8)
            guard step != 0 else { return }
            var response = padResponse
            if i == 0 {
                let value = min(100, max(0, response.sensitivity.rawValue + step))
                response.sensitivity = PadSensitivity.allCases[value]
                showToast("Touch sensitivity · \(value)")
            } else {
                let curves = VelocityCurve.allCases
                response.curve = curves[min(curves.count - 1, max(0, response.curve.rawValue + step))]
                showToast("Velocity scaling · \(response.curve.title)")
            }
            setPadResponse(response)
            return
        }
        if self.controls.turn(i, delta: delta, span: span) { return }
        if i == 0, self.session != nil, self.generation > 0 {
            let steps = live.residual.turn(delta, span: span)
            if steps != 0 {
                self.sendVolume("parameter.nudge", steps: steps)
            }
        }
    }

    func handleFixedVelocityTurn(_ step: Int) -> Bool {
        guard fixedPress != .idle else { return false }
        if step != 0 {
            fixedPress = .used
            adjustFixedVelocity(step)
        }
        return true
    }

    func handleButton(_ button: MK3Button, down: Bool) {
        if button != .shift { noteShiftUse() }
        if button == .settings {
            if down {
                guard settingsPress == .idle else { return }
                settingsTurns = [StepAccumulator(), StepAccumulator()]
                settingsPress = shiftHeld ? .used : .pending
                if shiftHeld {
                    showPadSettings()
                }
            } else {
                let recall = settingsPress == .pending
                settingsPress = .idle
                if recall, let window {
                    NSApp.activate(ignoringOtherApps: true)
                    if window.isMiniaturized { window.deminiaturize(nil) }
                    window.makeKeyAndOrderFront(nil)
                }
            }
            return
        }
        // Consume both edges of a settings touch, even if SETTINGS is released first.
        if let i = button.knobTouchIndex {
            if down && settingsPress != .idle { settingsTouches.insert(i); return }
            if !down && settingsTouches.remove(i) != nil { return }
        }
        if button == .fixedVel {
            if down {
                guard fixedPress == .idle else { return }
                if shiftHeld {
                    toggleLevels()
                } else {
                    fixedPress = .pending
                }
                return
            }
            defer { fixedPress = .idle }
            if fixedPress == .pending {
                let mode: VelocityMode = levelNote != nil || velocityMode != .fixed ? .fixed : padPreferences.dynamic
                selectVelocity(mode)
                showToast(mode == .fixed ? "Fixed velocity · \(padResponse.fixedVelocity)" : mode.title)
            }
            return
        }
        guard !controls.button(button, down: down) else { return }
        handleGlobalButton(button, down: down)
    }

    private func handleGlobalButton(_ button: MK3Button, down: Bool) {
        if button == .shift { self.shiftHeld = down; self.updateLEDs() }
        if down && button == .arrowLeft { self.bankDown() }
        if down && button == .arrowRight { self.bankUp() }
        if down && button == .tap { self.liveAction(self.shiftHeld ? "transport.metronome" : "transport.tap") }
        if button == .knobTouch1 {
            if down, self.session != nil, self.generation != 0 {
                self.gesture = UUID().uuidString
                self.sendVolume("gesture.begin")
            } else { self.endTouch() }
        }
        if down, button == .play || button == .stop {
            self.sendTransport(playing: button == .play)
        }
    }

    private func connectionChanged(_ connected: Bool) {
        self.status.stringValue = connected ? "MK3 connected" : "MK3 disconnected"
        self.mk3Connected = connected
        self.updateIndicators()
        if connected { self.updateLEDs() } else {
            if self.controls.page?.pageMode != .drum, self.session != nil { self.controls.select(.drum) }
            self.endTouch()
            self.releaseNotes()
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
                inputNotice.stringValue = ""
                inputStarted = true
                updateDesktopControls()
                input.start()
            default:
                _ = MK3InputMonitoringAccess.request()
                status.stringValue = "Input Monitoring is off"
                inputNotice.stringValue = "Allow Maschine Live in Input Monitoring, then reopen it."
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
        input.stop()
        if mk3Connected, controls.page?.pageMode != .drum, session != nil { controls.select(.drum) }
        releaseNotes()
        releasePanels()
        mk3Connected = false
        status.stringValue = "Hardware input is off."
        updateIndicators()
    }

    func receiveMeters(_ id: String, generation: Int, levels: [Int]) {
        guard session == id, controls.applyMeters(levels, generation: generation),
              let page = controls.page else { return }
        // Keep the latest meters behind overlays. Only repaint visible Mixer panels.
        var changed = false
        for i in liveFaces.indices {
            guard case let .controls(current, panel, status) = liveFaces[i], current.pageMode == .mixer else { continue }
            liveFaces[i] = .controls(page, panel: panel, status: status)
            changed = true
        }
        if changed { refreshPanels(continuous: true) }
    }

    func receiveSnapshot(_ id: String, state: LiveState, changed: Set<LiveState.Field> = Set(LiveState.Field.allCases)) {
        guard session == id, let name = state.selected, let bpm = state.tempo,
              let playing = state.playing else { return }
        let next = state.generation ?? 0
        if generation != next {
            gesture = nil
            live.residual = StepAccumulator()
            generation = next
        }
        live.timing = state.timing ?? ""
        showVersions(script: state.scriptVersion ?? "0.1")
        if name != live.selectedTrack { levelNote = nil }
        live.selectedTrack = name
        live.selectedColor = state.selectedColor ?? live.selectedColor
        live.tempo = bpm
        noteRepeater.setTempo(bpm)
        if let clock = state.clock {
            noteRepeater.setClock(hostNs: controls.clockOffset.map { Double(clock.ns) + $0 },
                                  beat: clock.beat, tempo: clock.tempo, running: clock.running)
        }
        livePlaying = playing
        volume = state.volume ?? ""
        volumeValue.stringValue = volume
        if let tracks = state.tracks { self.tracks = tracks }
        if changed.contains(.padMode) { activePadMode = state.padMode ?? "Drum" }
        syncRepeatMode(page: state.page?.pageMode)
        if let m = state.metronome { self.metronome = m }
        if let a = state.autoArm { self.autoArm = a }
        if let r = state.sessionRecord { self.sessionRecordOn = r }
        if let r = state.arrangementRecord { live.arrangementRecordOn = r }
        if let l = state.looping { self.looping = l }
        if let d = state.deviceLocked { self.deviceLocked = d }
        if let f = state.follow { self.follow = f }
        if let a = state.arranger { self.arranger = a }
        if let b = state.backToArranger { self.backToArranger = b }
        if let pIn = state.punchIn { self.punchIn = pIn }
        if let pOut = state.punchOut { self.punchOut = pOut }
        if let cap = state.canCaptureMidi { self.canCaptureMidi = cap }
        if let re = state.reEnableAuto { self.reEnableAuto = re }
        if let p = state.canMakePlayable { self.canMakePlayable = p }
        if var l = state.looper {
            if let beat = l.playheadBeat, let ns = l.playheadNs, let bpm = l.tempo {
                let loopWrap = (looping && (l.loopLength ?? 0) > 0) ? l.loopLength : nil
                l.playheadBeat = live.loopSmoother.beat(beat, anchorNs: ns, tempo: bpm, playing: l.playing == true,
                                                   wrap: loopWrap, loopStart: loopWrap != nil ? l.loopStart : nil)
            } else {
                live.loopSmoother.reset()
            }
            self.looper = l
        }
        var clip = state.clipView
        if let c = clip {
            var hasher = Hasher()
            hasher.combine(c.name); hasher.combine(c.loopStart); hasher.combine(c.loopEnd); hasher.combine(c.audio)
            let wrap = c.looping == false ? nil : (c.loopEnd - c.loopStart)
            clip?.beat = live.clipSmoother.beat(c.beat, anchorNs: c.anchorNs, tempo: c.tempo, playing: c.playing,
                                           wrap: wrap, key: hasher.finalize())
        } else {
            live.clipSmoother.reset()
        }
        self.clipView = clip
        controls.selectClipWaveformFile(state.clipView?.audio == true ? state.clipView?.filePath : nil)
        if let cues = state.page?.arrange?.cues { self.lastArrangeCues = cues }
        if let previous = take, previous.state == "count-in",
           let next = state.take, ["recording", "overdub"].contains(next.state) {
            if previous.arranger == false {
                // A Session take: the Arrangement position would name an unrelated place.
                live.recordCuePosition = "REC"
            } else {
                let bar = max(0.01, previous.bar)
                let numerator = max(1, previous.numerator ?? 4)
                // A little slack so 3.99999 beats reads 2.1.1, not 1.4.4.
                let position = max(0, previous.pos) + 1e-4
                let inBar = position.truncatingRemainder(dividingBy: bar)
                let unit = bar / Double(numerator)
                live.recordCuePosition = "\(Int(position / bar) + 1).\(Int(inBar / unit) + 1).\(Int(inBar.truncatingRemainder(dividingBy: unit) * 4) + 1)"
            }
            live.recordCueUntil = ProcessInfo.processInfo.systemUptime + min(0.8, 60 / max(1, live.tempo))
        } else if state.take == nil || state.take?.state == "count-in" {
            live.recordCueUntil = 0
        }
        self.take = state.take
        self.sound = state.sound
        if let notice = state.loadNotice, notice.id != live.lastLoadNoticeID {
            live.lastLoadNoticeID = notice.id
            if controls.pigmentsBrowserActive { pigments.status = notice.text }
            pigmentsEditor.loadNotice(notice.text)
            nativeEditor.loadNotice(notice.text)
            showToast(notice.text)
        }
        if !changed.isDisjoint(with: [.pigments, .pigmentsRead, .pigmentsRebuild]) {
            pigmentsEditor.receive(device: state.pigments, read: state.pigmentsRead, rebuild: state.pigmentsRebuild)
        }
        if !changed.isDisjoint(with: [.synth, .synthValues, .synthOptions, .synthMatrix, .synthRead, .synthLoad]) {
            nativeEditor.receive(device: state.synth, values: state.synthValues, options: state.synthOptions,
                                 matrix: state.synthMatrix, read: state.synthRead, load: state.synthLoad)
        }
        controls.receiveSound(state.sound)
        live.decoupledPadNotes = state.padNotes
        live.decoupledPadChords = state.padChords
        live.decoupledPadLabels = state.padLabels
        live.nextLayout = state.drums
        var page = state.page
        if let a = page?.arrange {
            let loopWrap = (a.loopOn && a.loopLength > 0) ? a.loopLength : nil
            page?.arrange?.beat = live.arrangeSmoother.beat(a.beat, anchorNs: a.anchorNs, tempo: a.tempo, playing: a.playing,
                                                       wrap: loopWrap, loopStart: loopWrap != nil ? a.loopStart : nil)
        } else {
            live.arrangeSmoother.reset()
        }
        if let k = page?.playheadClock {
            var hasher = Hasher()
            hasher.combine(page?.workspace); hasher.combine(page?.subtitle); hasher.combine(k.length)
            page?.playheadClock?.beat = live.eventsSmoother.beat(k.beat, anchorNs: k.anchorNs, tempo: k.tempo, playing: k.playing,
                                                            wrap: k.length, key: hasher.finalize())
        } else {
            live.eventsSmoother.reset()
        }
        if let page, controls.page != page || controls.waitingForMode { controls.receive(page) }
        pigmentsEditor.receive(page: controls.page)
        nativeEditor.receive(page: controls.page)
        if !changed.isDisjoint(with: [.drums, .page, .padMode, .padNotes, .padChords]) {
            applyLayout()
        }
        updateDesktopControls()
        updateLiveFaces()
        updateLEDs()
    }

    func recordHardwarePadFocus(_ pad: Int, nowNS: UInt64 = DispatchTime.now().uptimeNanoseconds) {
        guard levelNote == nil else { return }
        live.lastPad = pad
        focusDrumPad(pad)
        pruneHardwareEchoes(nowNS: nowNS)
        let notes = bank.notes
        if notes.indices.contains(pad), notes[pad] < 128 {
            live.pendingHardwareEchoes.append((note: notes[pad], timeNS: nowNS))
            if live.pendingHardwareEchoes.count > 32 {
                live.pendingHardwareEchoes.removeFirst(live.pendingHardwareEchoes.count - 32)
            }
        }
    }

    private func pruneHardwareEchoes(nowNS: UInt64) {
        live.pendingHardwareEchoes.removeAll { nowNS >= $0.timeNS && nowNS - $0.timeNS > Self.hardwareEchoWindowNS }
    }

    private func applyLayout(currentBank: PadBank? = nil) {
        let activeBank = currentBank ?? bank
        let notes: [UInt8]
        var chords: [[UInt8]]? = nil
        if controls.page?.pageMode == .chords, let pageChords = controls.page?.chords, pageChords.count == 16 {
            chords = pageChords.map { $0.compactMap { (0...127).contains($0) ? UInt8($0) : nil } }
            notes = chords!.map { $0.first ?? 128 }
        } else if activePadMode == "Chords", let decChords = live.decoupledPadChords, decChords.count == 16 {
            chords = decChords.map { $0.compactMap { (0...127).contains($0) ? UInt8($0) : nil } }
            notes = chords!.map { $0.first ?? 128 }
        } else if controls.page?.pageMode == .keys, let keys = controls.page?.notes, keys.count == 16 {
            notes = keys.map { (0...127).contains($0) ? UInt8($0) : 128 }
        } else if activePadMode == "Keys", let keys = live.decoupledPadNotes, keys.count == 16 {
            notes = keys.map { (0...127).contains($0) ? UInt8($0) : 128 }
        } else {
            notes = live.nextLayout?.notesInHIDOrder() ?? (0..<16).map(PadBank.note)
        }
        let rebind = notes != activeBank.notes || chords != activeBank.chords || live.nextLayout?.target != layout?.target
        if levelNote != nil && (rebind || !canUseLevels) { levelNote = nil }
        guard performance.bind(notes, chords: chords, deferWhileHeld: rebind) else { return }
        if rebind {
            live.lastPad = nil
            live.pendingHardwareEchoes.removeAll()
        } else {
            let nextSelected = live.nextLayout?.pads.first(where: \.selected)?.note
            let prevSelected = layout?.pads.first(where: \.selected)?.note
            if nextSelected != prevSelected {
                pruneHardwareEchoes(nowNS: DispatchTime.now().uptimeNanoseconds)
                if let nextSelected,
                   let match = live.pendingHardwareEchoes.firstIndex(where: { $0.note == nextSelected }) {
                    // Consume this delayed Auto-Select echo from an earlier hardware hit.
                    live.pendingHardwareEchoes.removeFirst(match + 1)
                    let lastNote = live.lastPad.flatMap { activeBank.notes.indices.contains($0) ? activeBank.notes[$0] : nil }
                    if live.pendingHardwareEchoes.isEmpty && nextSelected == lastNote {
                        live.lastPad = nil
                    }
                } else {
                    // Selection changed outside recent hardware strikes (e.g. mouse click in Live).
                    live.pendingHardwareEchoes.removeAll()
                    live.lastPad = nil
                }
            }
        }
        if levelNote != nil, live.lastPad == nil, let selected = live.nextLayout?.pads.first(where: \.selected) {
            levelNote = selected.note
        }
        layout = live.nextLayout
    }

    func statusContext() -> StatusContext {
        StatusContext(
            trackName: live.selectedTrack,
            trackColor: live.selectedColor,
            padMode: activePadMode,
            playing: livePlaying,
            recording: live.arrangementRecordOn || sessionRecordOn || layout?.record == "finish",
            arrangementRecord: live.arrangementRecordOn,
            tempo: live.tempo,
            metronome: metronome,
            autoArm: autoArm,
            deviceLocked: deviceLocked,
            masterMode: controls.masterMode.rawValue,
            stripMode: controls.stripMode.rawValue,
            noteRepeat: nativeEditor.launcherOpen ? nil : noteRepeater.status,
            touchedKnobs: controls.touched,
            toast: toast,
            canMakePlayable: canMakePlayable,
            buttonMenu: controls.buttonMenu(looper: looper, arranger: arranger, looping: looping),
            legend: controls.legend,
            recordLabel: take?.label,
            knobScope: controls.page?.pageMode == .drum ? sound.flatMap { $0.scope == "Kit" ? "Kit" : ["Track", "Instrument"].contains($0.scope) ? nil : "Pad" } : nil,
            drumClipAvailable: clipView != nil,
            arranger: arranger,
            layering: looper.overdub,
            punchIn: punchIn || (looper.punchIn == true),
            punchOut: punchOut || (looper.punchOut == true),
            backToArranger: backToArranger,
            canCaptureMidi: canCaptureMidi,
            arrangeHudActive: controls.showsArrangeHud
        )
    }

    /// Keys and Chords arpeggiate held notes; drum pads repeat together.
    func syncRepeatMode(page: PageMode? = nil) {
        let melodic: [PageMode] = [.keys, .chords]
        let pad = PageMode(rawValue: activePadMode) ?? .drum
        noteRepeater.setArpMode(melodic.contains(pad) || melodic.contains(page ?? controls.page?.pageMode ?? .drum))
    }

    func updateLiveFaces(continuous: Bool = false) {
        guard session != nil, !live.selectedTrack.isEmpty else { return }
        var notes = [String]()
        let status = statusContext()
        let mode = controls.page?.pageMode ?? .drum
        let drumLabels = [
            "Undo", "Redo", "Capture MIDI", "Quantize",
            status.knobScope.map { "Knobs: \($0)" } ?? "", status.drumClipAvailable ? "Clip" : "", "",
            status.canMakePlayable ? "Make playable" : ""
        ]
        let now = DispatchTime.now().uptimeNanoseconds
        if !continuous {
            let soft = mode == .drum ? drumLabels
                : activeEditor.map { $0.buttonLabels() } ?? controls.page?.softLabels ?? []
            let labels: [String]
            if levelNote != nil {
                labels = (0..<16).map { String(PadBank.level($0)) }
            } else if let pads = controls.page?.pads, pads.count == 16 {
                labels = pads
            } else if ["Keys", "Chords"].contains(activePadMode), let dec = live.decoupledPadLabels, dec.count == 16 {
                labels = dec
            } else if activePadMode == "Drum", let layout, layout.hasRack {
                labels = (0..<16).map { layout.pads[PadBank.printedIndex($0)].name }
            } else {
                labels = []
            }
            if live.lastDevicePadLabels != labels {
                live.lastDevicePadLabels = labels
                device.setPadLabels(labels)
            }
            let tipKey = (page: guidePage, soft: soft, arranger: arranger)
            if live.lastTooltipKey.map({ $0.page != tipKey.page || $0.soft != tipKey.soft || $0.arranger != tipKey.arranger }) ?? true {
                live.lastTooltipKey = tipKey
                device.updateTooltips(page: tipKey.page, softLabels: tipKey.soft, arranger: tipKey.arranger)
            }
        }
        liveFaces = displayFaces(status: status, mode: mode, drumLabels: drumLabels, now: now)
        if let page = controls.page, let notice = page.routingNotice {
            if !notice.isEmpty { notes.append(notice) }
        } else {
            if let target = live.nextLayout?.target, !target.isEmpty && target != live.selectedTrack { notes.append("Pads play " + target) }
            if let status = live.nextLayout?.status, !status.isEmpty { notes.append(status) }
        }
        if live.nextLayout != layout { notes.append("Release the pads to switch bank") }
        liveStatus.stringValue = notes.joined(separator: "  ·  ")
        setVisible(liveStatus, !notes.isEmpty)
        refreshPanels(continuous: continuous)
    }

    private func displayFaces(status: StatusContext, mode: PageMode, drumLabels: [String], now: UInt64) -> [PanelFace] {
        let showPattern = controls.pinnedMenu == .pattern && arranger
        if let editor = activeEditor, nativeEditor.launcherOpen || !showPattern {
            let view = editor.view(rows: nativeEditor.launcherOpen ? [] : controls.page?.rows ?? [], touched: controls.touched, shift: shiftHeld)
            return [.pigmentsEditor(view, panel: 0, status: status), .pigmentsEditor(view, panel: 1, status: status)]
        }
        if !showPattern, controls.showsSoundKnobs, let sound = sound.map(pigmentsLabels) {
            return [.controls(sound, panel: 0, status: status), .controls(sound, panel: 1, status: status)]
        }
        var faces = pageFaces(status: status, now: now)
        if showPattern {
            let pos = patternPlayhead(at: now)
            let hud = PanelFace.PatternHUD(
                startBar: looper.startBar,
                endBar: looper.endBar,
                lengthBars: looper.lengthBars,
                loopStart: looper.loopStart ?? 0,
                loopLength: looper.loopLength ?? (Double(looper.bars) * (looper.bar ?? 4)),
                bar: looper.bar ?? 4,
                playhead: pos,
                playheadLabel: patternPlayheadLabel(pos),
                looping: looping,
                overdub: looper.overdub,
                punchIn: punchIn || (looper.punchIn == true),
                punchOut: punchOut || (looper.punchOut == true),
                cues: lastArrangeCues
            )
            if mode != .arrange || controls.page?.arrange == nil {
                faces[0] = .patternHUD(hud, panel: 0, status: status)
            }
            faces[1] = .patternHUD(hud, panel: 1, status: status)
            return faces
        }
        if let note = levelNote, mode == .drum {
            let pad = layout?.pads.first { $0.note == note }
            faces[1] = .velocities(note: note, name: pad?.name ?? "", held: bank.held.union(controls.controlPads), status: status)
            return faces
        }
        let showClip = mode == .drum ? showClipOnDrum && status.drumClipAvailable :
            controls.page?.preview == "clip" || [.keys, .chords].contains(mode) || mode == .arrange && controls.page?.arrange?.wide == false
        if showClip {
            let labels = mode == .drum ? drumLabels : controls.page?.softLabels ?? []
            let active = mode == .drum ? (sound?.scope == "Kit" ? [4, 5] : [5]) : controls.page?.softActive ?? []
            var displayClip = clipView
            displayClip?.waveform = controls.clipWaveform
            let beat = displayClip?.playheadBeat(at: now, clockOffset: controls.clockOffset, arrangement: controls.page?.arrange)
            let recording = displayClip?.recording == true || displayClip?.overdub == true
            faces[1] = .clipView(displayClip, playhead: beat, heldPitches: recording ? bank.activePitches : [],
                                     softLabels: Array(labels.dropFirst(4)),
                                     softActive: Set(active.filter { $0 >= 4 }.map { $0 - 4 }), status: status)
        }
        return faces
    }

    private func pageFaces(status: StatusContext, now: UInt64) -> [PanelFace] {
        if let page = controls.page, page.pageMode != .drum {
            if page.pageMode == .browser {
                if controls.pigmentsBrowserActive {
                    let card = pigments.browserCard(trackName: live.selectedTrack)
                    return [.pigmentsBrowser(card, detail: false, waveform: nil, status: status),
                                 .pigmentsBrowser(card, detail: true, waveform: controls.waveform, status: status)]
                } else {
                    return [.browser(page, detail: false, waveform: nil, status: status),
                                 .browser(page, detail: true, waveform: controls.waveform, status: status)]
                }
            } else {
                var page = pigmentsLabels(page)
                if page.workspace == "Slices" { page.samplePeaks = controls.waveform?.peaks }
                page.arrangementColumn = page.arrange?.column(at: now, offset: controls.clockOffset)
                page.arrangePlayheadLabel = controls.showsArrangeHud ? page.arrange?.playheadBarBeat(at: now, offset: controls.clockOffset) : nil
                page.eventsColumn = eventsColumn(page, at: now)
                if page.pageMode == .step { page.stepPlayhead = controls.playhead }
                return [.controls(page, panel: 0, status: status), .controls(page, panel: 1, status: status)]
            }
        }
        if let layout, !layout.target.isEmpty || layout.hasRack {
            let selectedIndex = layout.hasRack
                ? (live.lastPad.map(PadBank.printedIndex) ?? layout.pads.firstIndex(where: \.selected))
                : nil
            let pad = layout.hasRack ? (selectedIndex.map { layout.pads[$0] } ?? layout.pads[0]) : nil
            let left = layout.hasRack
                ? PanelFace.drums(layout, selectedIndex: selectedIndex, status: status)
                : .track(name: live.selectedTrack, tempo: live.tempo, status: status)
            let scene = layout.scene.flatMap { $0 > 0 ? $0 : nil }
            // The track is already named above it; the only thing worth adding is the scene a Session take lands in.
            let destination: String
            if layout.target.isEmpty {
                destination = layout.status
            } else if !arranger, let scene, layout.record == "finish" {
                destination = "Recording into scene \(scene)"
            } else {
                destination = ""
            }
            return [left, .drumDetail(pad: pad, editTrack: layout.target.isEmpty ? live.selectedTrack : layout.target,
                                          tempo: live.tempo, playing: livePlaying, volume: volume,
                                          recordTarget: destination, status: status)]
        } else {
            return [.track(name: live.selectedTrack, tempo: live.tempo, status: status),
                         .transport(playing: livePlaying, volume: volume, status: status)]
        }
    }

    private func advanceTimeline() {
        let now = DispatchTime.now().uptimeNanoseconds
        var changed = false
        for i in liveFaces.indices {
            switch liveFaces[i] {
            case let .clipView(view?, old, held, labels, active, status):
                let beat = view.playheadBeat(at: now, clockOffset: controls.clockOffset, arrangement: controls.page?.arrange)
                guard view.column(at: old) != view.column(at: beat) else { continue }
                liveFaces[i] = .clipView(view, playhead: beat, heldPitches: held, softLabels: labels, softActive: active, status: status)
            case let .controls(current, panel, status) where current.pageMode == .arrange:
                var page = current
                let column = page.arrange?.column(at: now, offset: controls.clockOffset)
                let label = status?.arrangeHudActive == true ? page.arrange?.playheadBarBeat(at: now, offset: controls.clockOffset) : nil
                guard page.arrangementColumn != column || page.arrangePlayheadLabel != label else { continue }
                page.arrangementColumn = column
                page.arrangePlayheadLabel = label
                liveFaces[i] = .controls(page, panel: panel, status: status)
            case let .controls(current, panel, status) where current.workspace == "Events" || current.workspace == "Automation":
                var page = current
                let column = eventsColumn(page, at: now)
                guard page.eventsColumn != column else { continue }
                page.eventsColumn = column
                liveFaces[i] = .controls(page, panel: panel, status: status)
            case let .patternHUD(hud, panel, status):
                var next = hud
                next.playhead = patternPlayhead(at: now)
                next.playheadLabel = patternPlayheadLabel(next.playhead)
                guard (panel == 0 && next.playheadColumn != hud.playheadColumn)
                        || (panel == 1 && next.playheadLabel != hud.playheadLabel) else { continue }
                liveFaces[i] = .patternHUD(next, panel: panel, status: status)
            default: continue
            }
            changed = true
        }
        if changed { refreshPanels(continuous: true) }
    }

    /// Updates the Step sequencer playhead cell on the left display in lockstep with the pad LEDs.
    func updateStepPlayhead(_ step: Int?) {
        guard !liveFaces.isEmpty,
              case let .controls(current, 0, status) = liveFaces[0],
              current.pageMode == .step,
              current.stepPlayhead != step else { return }
        var page = current
        page.stepPlayhead = step
        liveFaces[0] = .controls(page, panel: 0, status: status)
        refreshPanels(continuous: true)
    }

    /// Events (0..<896 across both displays) or Automation (448..<896 on panel 1), or nil while stopped/empty.
    func eventsColumn(_ page: ControlPage, at now: UInt64) -> Int? {
        guard let clock = page.playheadClock, clock.playing,
              let length = clock.length, length > 0 else { return nil }
        let position = clock.position(at: now, offset: controls.clockOffset)
        if page.workspace == "Events", page.picture != nil {
            return max(0, min(895, Int(896 * position / length)))
        }
        if page.workspace == "Automation", (page.picture?.count ?? 0) > 3 {
            return 448 + max(0, min(447, Int(448 * position / length)))
        }
        return nil
    }

    /// The song position the PATTERN view shows, moving on from Live's last reading while playing.
    func patternPlayhead(at now: UInt64) -> Double {
        guard let beat = looper.playheadBeat, let ns = looper.playheadNs, let bpm = looper.tempo else { return looper.playhead ?? 0 }
        var position = PlayheadClock(beat: beat, tempo: bpm, playing: looper.playing == true, anchorNs: ns)
            .position(at: now, offset: controls.clockOffset)
        if looping, let start = looper.loopStart, let length = looper.loopLength, length > 0,
           beat < start + length, position >= start + length {
            position = start + (position - start).truncatingRemainder(dividingBy: length)
        }
        return position
    }

    private func patternPlayheadLabel(_ position: Double) -> String {
        var settings = looper
        settings.playhead = position
        return settings.playheadBarBeat
    }

    var canUseLevels: Bool {
        activePadMode == "Drum" && (controls.page?.pageMode ?? .drum) == .drum && !controls.waitingForMode
    }

    @objc func toggleLevels() {
        if levelNote != nil {
            levelNote = nil
        } else {
            guard canUseLevels else { showToast("Use PAD MODE for 16 Velocities"); return }
            let notes = bank.notes
            let pitch = live.lastPad.map { notes[$0] } ?? layout?.pads.first(where: \.selected)?.note ?? notes[12]
            guard pitch < 128 else { showToast("Select a playable drum"); return }
            levelNote = pitch
        }
        updateLiveFaces()
        updateLEDs()
    }

    func samplePad(_ pad: Int, pressure: Int, flags: Int = 0, hardware: Bool = false) {
        if !controls.pad(pad, pressure: pressure, flags: flags, hardware: hardware) {
            performance.sample(pad, pressure: pressure, flags: flags, hardware: hardware)
        }
    }

    private func flushPadFeedback(urgent: Bool) {
        let state = performance.uiState
        applyLayout(currentBank: state.bank)
        updateDesktopControls(isBusy: state.busy)
        updateLiveFaces(continuous: !urgent)
        updateLEDs(currentBank: state.bank, peaking: state.peaking)
    }

    func schedulePadFeedback() {
        guard !padFeedbackPending else { return }
        padFeedbackPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.padFeedbackPending = false
            self.flushPadFeedback(urgent: true)
        }
    }

    private func liveAction(_ action: String, fields: [String: Any] = [:]) {
        bridge?.command(action, session: session, fields: fields)
    }

    @objc private func willSleep() {
        controls.closeModifierMenu()
        if controls.page?.pageMode != .drum, session != nil { controls.select(.drum) }
        controls.cancelTouches()
        shiftHeld = false
        endTouch()
        panicNotes()
    }

    @objc func panicNotes() {
        finishDesktopHit()
        noteRepeater.stopAll()
        pigments.stopPreview()
        peakingPads.removeAll()
        performance.release(waitForRelease: true)
        applyLayout()
        updateDesktopControls()
        updateLiveFaces()
        updateLEDs()
    }

    func updateDesktopControls(isBusy: Bool? = nil) {
        let busy = isBusy ?? performance.busy
        let bound = session != nil && layout == live.nextLayout
        previousBank.isEnabled = bound && layout?.hasRack == true && !busy
        nextBank.isEnabled = previousBank.isEnabled
        setVisible(reference, bound && layout?.canReference == true)
        setVisible(makePlayableButton, session != nil && canMakePlayable)
        reference.isEnabled = !busy
        sessionRecord.isEnabled = session != nil && (arranger || (bound && (layout?.record == "start" || layout?.record == "finish" || !(layout?.target.isEmpty ?? true))))
        let finishing = arranger ? live.arrangementRecordOn : layout?.record == "finish" || sessionRecordOn
        let action = arranger ? (finishing ? "Stop Recording" : "Arrangement Record")
            : (finishing ? "Finish Recording" : "Session Record")
        let recordIcon = finishing ? recordStopImage : recordStartImage
        if sessionRecord.image !== recordIcon { sessionRecord.image = recordIcon }
        sessionRecord.contentTintColor = finishing ? .systemRed : nil
        if arranger {
            sessionRecord.toolTip = action
        } else if let layout, let scene = layout.scene, scene > 0 {
            sessionRecord.toolTip = "\(action) · \(layout.target) · Scene \(scene)"
        } else { sessionRecord.toolTip = action }
        for button in liveButtons {
            button.isEnabled = !inputStarted && session != nil && generation > 0
        }
        volumeValue.isHidden = session == nil || volume.isEmpty
        controls.chooser.isEnabled = session != nil
    }

    @objc func hitPad() {
        guard canHitPad else { return }
        // HID index 12 is the bottom-left printed pad.
        samplePad(12, pressure: padResponse.pressure(forVelocity: 100, pad: 12))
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
        guard sessionRecord.isEnabled else { return }
        liveAction("transport.record")
    }

    @objc private func bankUp() {
        if nextBank.isEnabled { drumCommand("drum.bank", delta: 1) }
    }

    @objc private func bankDown() {
        if previousBank.isEnabled { drumCommand("drum.bank", delta: -1) }
    }

    func drumCommand(_ action: String, delta: Int = 0) {
        guard let binding = layout?.generation else { return }
        bridge?.command(action, session: session, fields: ["generation": binding, "delta": delta])
    }

    /// The knobs follow the last drum you hit. Wait for a short pause in the playing and never move
    /// the knobs' target while one is touched, so fast rolls don't make Live re-select on every hit.
    private func focusDrumPad(_ pad: Int) {
        drumFocus?.cancel()
        guard controls.page?.pageMode == .drum, sound?.scope != "Kit", bank.notes.indices.contains(pad),
              bank.notes[pad] < 128 else { return }
        let note = Int(bank.notes[pad])
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.controls.touched.isEmpty, self.layout?.pads.first(where: { $0.note == note })?.selected != true
            else { return }
            self.drumPadAction("drum.select", note: note)
        }
        drumFocus = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    func drumPadAction(_ action: String, note: Int) {
        guard let binding = layout?.generation else { return }
        bridge?.command(action, session: session, fields: ["generation": binding, "note": note])
    }

    var abletonUserLibraryURL: URL {
        MK3Paths.userLibrary
    }

    /// The page name the button guide uses: "Pigments" while the editor replaces the Device page.
    var guidePage: String {
        let mode = controls.page?.pageMode ?? .drum
        if mode == .session, let grid = controls.page?.workspace { return grid }
        return mode == .device ? activeEditor?.guideName ?? mode.rawValue : mode.rawValue
    }

    /// On a Pigments device, show the preset's macro names (from its state, by id) instead of "Macro 1–4".
    func pigmentsLabels(_ page: ControlPage) -> ControlPage {
        guard pigmentsEditor.hasDevice, let macros = pigmentsEditor.macroNames() else { return page }
        let names = Dictionary(uniqueKeysWithValues: macros.prefix(4).enumerated().map { ("Macro \($0 + 1)", $1) })
        return page.relabeled(names)
    }

    /// The Pigments Save naming sheet: the suggestion selected, Return saves, Escape cancels. Non-blocking, so the
    /// hardware keeps running while it is up.
    func askPatchName(suggested: String, title: String = "Save Pigments patch",
                      detail: String = "Saved to MK3Live Pigments › User in your User Library. A patch with the same name is replaced.",
                      answer: @escaping (String?) -> Void) {
        // One sheet at a time: a second SHIFT + FILE while it is up just brings it forward.
        if let sheet = window.attachedSheet {
            NSApp.activate(ignoringOtherApps: true)
            sheet.makeKeyAndOrderFront(nil)
            return
        }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: suggested)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        if !window.isVisible { window.makeKeyAndOrderFront(nil) }
        NSApp.activate(ignoringOtherApps: true)
        alert.beginSheetModal(for: window) { response in
            answer(response == .alertFirstButtonReturn ? field.stringValue : nil)
        }
        // Selecting before the sheet is on screen doesn't take; wait for it.
        DispatchQueue.main.async { field.selectText(nil) }
    }

    func loadCurrentPigmentsPreset() {
        guard let preset = pigments.currentPreset else { return }
        pigmentsLoadToken += 1
        let loadToken = pigmentsLoadToken
        let targetTrack = live.selectedTrack
        let expectedSession = session
        pigments.stopPreview()
        guard let archive = try? pigments.archive(for: preset) else {
            pigments.status = "Couldn’t read \(preset.name)"
            updateLiveFaces()
            return
        }
        pigments.status = "Loading \(preset.name)…"
        updateLiveFaces()
        pigments.writeScratch(archive: archive, libraryRoot: abletonUserLibraryURL, boost: []) { [weak self] result in
            guard let self, self.pigmentsLoadToken == loadToken, self.session == expectedSession else { return }
            guard targetTrack.isEmpty || self.live.selectedTrack == targetTrack else {
                self.pigments.status = "Track changed · load cancelled"
                self.updateLiveFaces()
                return
            }
            guard case let .success(built) = result else {
                self.pigments.status = "Export failed"
                self.updateLiveFaces()
                return
            }
            // The scratch Rack file is "MK3 Pigments A/B"; Live names the loaded Rack after the preset instead.
            var fields: [String: Any] = ["parts": built.parts, "loadToken": loadToken, "rackName": preset.name]
            if !targetTrack.isEmpty { fields["targetTrack"] = targetTrack }
            if let replaceId = self.pigmentsEditor.focusedID(onTrack: targetTrack) { fields["replaceId"] = replaceId }
            self.bridge?.command("browser.load_file", session: self.session, fields: fields)
            self.pigments.markLoaded(preset)
            self.pigmentsEditor.cacheMacroNames(preset.macroNames, forID: built.id)
            self.pigments.status = "Sent \(preset.name) → \(targetTrack)"
            self.updateLiveFaces()
        }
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
        live.residual = StepAccumulator()
    }

    func releaseNotes() {
        controls.closeModifierMenu()
        controls.cancelTouches()
        controls.resetHardwareTouches()
        controls.resetPads()
        shiftHeld = false
        peakingPads.removeAll()
        fixedPress = .idle
        settingsPress = .idle
        settingsTouches.removeAll()
        levelNote = nil
        performance.release()
        applyLayout()
        updateDesktopControls()
        updateLiveFaces()
    }

    func updateLEDs(currentBank: PadBank? = nil, peaking: Set<Int>? = nil) {
        guard mk3Connected, !ledPending else {
            ledDirty = mk3Connected
            device.scheduleLights()
            return
        }
        ledDirty = false
        ledPending = true
        let probe = liveBenchmark?.activeInput
        let value = ledFrame(currentBank: currentBank, peaking: peaking)
        liveBenchmark?.record("ledGenerated", at: DispatchTime.now().uptimeNanoseconds, input: probe)
        device.scheduleLights(value)
        ledQueue.async {
            let prior = probe != nil ? self.hid.pushCount : 0
            self.hid.push(frame: value)
            if probe != nil, self.hid.pushCount > prior, self.hid.lastPushResults == (0, 0) {
                let time = DispatchTime.now().uptimeNanoseconds
                DispatchQueue.main.async { self.liveBenchmark?.record("ledWritten", at: time, input: probe) }
            }
            DispatchQueue.main.async {
                self.ledPending = false
                if self.ledDirty { self.updateLEDs() }
            }
        }
    }

    static func convertRows(_ canvas: CGContext, _ dirtyRegions: [MK3DisplayProtocol.DirtyRect], into pixels: inout [UInt8]) {
        // Convert only the dirty rects themselves; merge full-width row bands into contiguous SIMD spans.
        let width = MK3DisplayProtocol.width
        var fullRows = [Range<Int>]()
        for region in dirtyRegions where !region.isEmpty {
            if region.x.lowerBound == 0 && region.x.upperBound == width {
                fullRows.append(region.y)
            } else {
                MK3DisplayProtocol.rgb565(from: canvas, rect: region, into: &pixels)
            }
        }
        guard !fullRows.isEmpty else { return }
        var convertedThrough = 0
        for rows in fullRows.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            let start = max(convertedThrough, rows.lowerBound)
            guard start < rows.upperBound else { continue }
            convertedThrough = rows.upperBound
            MK3DisplayProtocol.rgb565(from: canvas, rows: start..<convertedThrough, into: &pixels)
        }
    }

    func ledFrame(currentBank: PadBank? = nil, peaking: Set<Int>? = nil) -> MK3LEDFrame {
        var lights = MK3LEDFrame()
        setPadLights(&lights, bank: currentBank ?? bank, peaking: peaking ?? peakingPads)
        setButtonLights(&lights)
        return lights
    }

    private func setPadLights(_ lights: inout MK3LEDFrame, bank activeBank: PadBank, peaking: Set<Int>) {
        let colors: [String: MK3ColorGroup] = ["empty": .white, "key": .blue, "root": .cyan, "clip": .blue,
                                                      "playing": .green, "record": .red, "queued": .warmYellow]
        let held = activeBank.held.union(peaking).union(controls.controlPads)
        let modEditor = activeEditor.flatMap { $0.modAssignActive ? $0 : nil }
        for i in 0..<16 {
            if let modEditor {
                let (color, level) = modEditor.padLight(printed: PadBank.printedIndex(i), page: shiftHeld ? 1 : 0)
                lights.setPad(i, color: controls.controlPads.contains(i) ? .white : color,
                              brightness: controls.controlPads.contains(i) ? .flash : level)
            } else if shiftHeld, let shortcut = PadShortcut.forHIDPad(i) {
                let pressed = activeBank.isDown(i) || held.contains(i)
                lights.setPad(i, color: pressed ? .white : shortcut.color, brightness: pressed ? .flash : .bright)
            } else if controls.playhead == i || held.contains(i) {
                lights.setPad(i, color: .white, brightness: .flash)
            } else if levelNote != nil {
                let row = PadBank.printedIndex(i) / 4
                let shades: [MK3ColorGroup] = [.blue, .cyan, .warmYellow, .red]
                lights.setPad(i, color: shades[row], brightness: .bright)
            } else if let palette = controls.page?.lights, palette.count == 16 {
                lights.setPad(i, color: colors[palette[i]] ?? .off, brightness: palette[i] == "off" ? .dim : palette[i] == "empty" ? .dimFlash : .bright)
            } else if let layout, layout.hasRack {
                let pad = layout.pads[PadBank.printedIndex(i)]
                lights.setPad(i, color: pad.occupied ? .drumColor(pad.color) : .white,
                              brightness: !pad.occupied || pad.muted ? .dimFlash : .bright)
            } else { lights.setPad(i, color: .blue, brightness: .dimFlash) }
        }
    }

    private func setButtonLights(_ lights: inout MK3LEDFrame) {
        let mode = controls.page?.pageMode ?? .drum
        for (button, page) in PageControls.modeButtons {
            let isScreen = page == mode
            let isPad = page.rawValue == activePadMode && page.controlsPads
            lights.setWhiteButton(button, brightness: isScreen ? 63 : isPad ? 38 : 12)
        }
        lights.setWhiteButton(.fixedVel, brightness: levelNote != nil || velocityMode == .fixed ? 63 : 12)
        lights.setWhiteButton(.shift, brightness: shiftHeld ? 63 : 12)
        lights.setWhiteButton(.select, brightness: controls.selectHeld ? 63 : (mode == .step ? 16 : 10))
        lights.setWhiteButton(.erase, brightness: controls.eraseHeld ? 63 : ([.step, .session, .drum].contains(mode) ? 16 : 10))
        lights.setWhiteButton(.mute, brightness: controls.muteHeld ? 63 : 12)
        lights.setWhiteButton(.solo, brightness: controls.soloHeld ? 63 : 12)
        lights.setWhiteButton(.volume, brightness: controls.masterMode == .volume ? 63 : 12)
        lights.setWhiteButton(.swing, brightness: (controls.swingHeld || controls.masterMode == .swing) ? 63 : 12)
        lights.setWhiteButton(.tempo, brightness: controls.masterMode == .tempo ? 63 : 12)
        lights.setWhiteButton(.noteRepeat, brightness: noteRepeater.isEnabled ? 63 : 12)
        lights.setWhiteButton(.pitch, brightness: controls.stripMode == .pitch ? 63 : 10)
        lights.setWhiteButton(.mod, brightness: controls.stripMode == .mod ? 63 : 10)
        lights.setWhiteButton(.performFX, brightness: controls.stripMode == .perform ? 63 : 10)
        lights.setWhiteButton(.notes, brightness: controls.stripMode == .notes ? 63 : 10)
        if session != nil {
            lights.setWhiteButton(.play, brightness: livePlaying ? 63 : 16)
            lights.setWhiteButton(.stop, brightness: livePlaying ? 16 : 63)
            lights.setWhiteButton(.tap, brightness: 16)
            lights.setWhiteButton(.auto, brightness: (autoArm || (arranger && reEnableAuto)) ? 63 : 12)
            lights.setWhiteButton(.lock, brightness: deviceLocked ? 63 : 12)
            lights.setWhiteButton(.follow, brightness: follow ? 63 : 12)
            lights.setWhiteButton(.restart, brightness: looping ? 42 : 12)
            lights.setWhiteButton(.arranger, brightness: mode == .arrange || controls.page?.workspace == "Sections" ? 63 : arranger ? 36 : 12)
            lights.setWhiteButton(.scene, brightness: mode == .session && controls.page?.workspace != "Sections" ? 63 : arranger ? 12 : 36)
            lights.setWhiteButton(.duplicate, brightness: controls.duplicateHeld ? 63 : 14)
            lights.setWhiteButton(.macroSet, brightness: 14)
            lights.setWhiteButton(.variation, brightness: 14)
            // Pigments editor: SAMPLING holds mod assign, SHIFT + FILE saves.
            let editing = activeEditor?.isActive == true
            lights.setIndexedButton(.sampling, color: editing ? .white : .off,
                                    brightness: activeEditor?.modAssignActive == true ? .bright : .dim)
            lights.setWhiteButton(.fileSave, brightness: editing ? (shiftHeld ? 40 : 14) : 0)
            // Group A–H RGB LEDs lit with each Ableton track's color!
            let groups: [MK3Button] = [.g1, .g2, .g3, .g4, .g5, .g6, .g7, .g8]
            for (i, button) in groups.enumerated() {
                if i < tracks.count {
                    let t = tracks[i]
                    let color = MK3ColorGroup.drumColor(t.color)
                    let level: MK3Brightness = t.selected ? .bright : t.mute ? .dimFlash : .dim
                    lights.setIndexedButton(button, color: color, brightness: level)
                } else {
                    lights.setIndexedButton(button, color: .off, brightness: .dim)
                }
            }
            let recording = live.arrangementRecordOn || layout?.record == "finish" || sessionRecordOn
            // While a take records, REC pulses on the beat. Waiting for launch holds it half lit.
            let pulse: UInt8? = take.map { $0.state == "waiting" ? 40 : (Int($0.pos) % 2 == 0 ? 63 : 18) }
            lights.setWhiteButton(.rec, brightness: pulse ?? (controls.recordHeld || recording ? 63 :
                                  mode == .session || layout?.record == "start" ? 20 : 14))
            lights.setWhiteButton(.pattern, brightness: controls.pinnedMenu == .pattern ? 63 : 14)
            lights.setWhiteButton(.events, brightness: controls.pinnedMenu == .events ? 63 : 14)
            let showBank = mode != .drum || layout?.hasRack == true
            for button in [MK3Button.arrowLeft, .arrowRight] {
                lights.setWhiteButton(button, brightness: showBank ? 20 : 0)
            }
            setScreenButtonLights(&lights, mode: mode)
        }
    }

    private func setScreenButtonLights(_ lights: inout MK3LEDFrame, mode: PageMode) {
        let soft: [MK3Button] = [.d1, .d2, .d3, .d4, .d5, .d6, .d7, .d8]
        let menu = controls.buttonMenu(looper: looper, arranger: arranger, looping: looping)
        for (i, button) in soft.enumerated() {
            if nativeEditor.launcherOpen {
                lights.setWhiteButton(button, brightness: i == 7 ? 63 : 0)
                continue
            }
            if let menu {
                let enabled = i < menu.labels.count && !menu.labels[i].isEmpty
                let active = menu.active.contains(i)
                lights.setWhiteButton(button, brightness: active ? 63 : enabled ? 28 : 0)
                continue
            }
            if let r = noteRepeater.status, mode != .browser {
                let active: Bool
                let enabled: Bool
                switch i {
                case 0...3: active = i == r.division; enabled = true
                case 4: active = r.triplet; enabled = true
                case 5...7 where r.arp != nil:
                    active = NoteRepeatStatus.arpStyles.firstIndex(of: r.arp!) == i - 5; enabled = true
                case 7: active = r.latched; enabled = true
                default: active = false; enabled = false
                }
                lights.setWhiteButton(button, brightness: active ? 63 : enabled ? 18 : 0)
                continue
            }
            if mode == .browser && controls.pigmentsBrowserActive {
                let active = (i == 5 && pigments.autoPreview) || (i == 7 && pigments.currentPreset != nil)
                lights.setWhiteButton(button, brightness: active ? 63 : 24)
                continue
            }
            let page = controls.page
            let enabled: Bool
            let highlighted: Bool
            switch mode {
            case .mixer, .channel, .arrange:
                enabled = page?.softLabels?.indices.contains(i) == true && page?.softLabels?[i].isEmpty == false
                highlighted = page?.softActive?.contains(i) == true
            case .device where activeEditor != nil:
                let editor = activeEditor!
                let soft = editor.softLights()
                enabled = soft.enabled.contains(i)
                highlighted = i == 7 ? editor.d8Highlighted : soft.active == i
            case .device:
                enabled = page?.softKeys?.contains(i) == true
                highlighted = (page?.activeBank ?? -1) % 8 == i && enabled
            case .session:
                enabled = page?.softKeys?.contains(i) == true || i < (page?.scenes?.count ?? 0) || (i >= 4 && i - 4 < (page?.columns?.count ?? 0))
                highlighted = page?.softActive?.contains(i) == true
            case .keys, .chords, .step:
                enabled = page?.softKeys?.contains(i) == true
                highlighted = page?.softActive?.contains(i) == true
            case .browser:
                enabled = page?.softKeys?.contains(i) == true || (i == 1 && pigments.isAvailable)
                highlighted = false
            case .drum: // Drum: D1–D4 Undo/Redo/Capture/Quantize, D5 Knobs Pad/Kit, D6 Clip, D8 Make playable
                // Without a Drum Rack the knobs edit the instrument: there is no kit or pad to switch between.
                let hasScope = sound.map { !["Track", "Instrument"].contains($0.scope) } ?? false
                enabled = i < 4 || (i == 4 && hasScope) || (i == 5 && clipView != nil) || (i == 7 && canMakePlayable)
                highlighted = (i == 5 && showClipOnDrum && clipView != nil) || (i == 4 && sound?.scope == "Kit")
            }
            lights.setWhiteButton(button, brightness: highlighted ? 63 : enabled ? 28 : 0)
        }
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
        timeline.active = false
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

    /// The main window or the verification faceplate is showing the displays.
    var previewVisible: Bool { window?.occlusionState.contains(.visible) == true }

    @objc private func previewVisibilityChanged(_ note: Notification) {
        guard let changed = note.object as? NSWindow else { return }
        let visible = changed.occlusionState.contains(.visible)
        if changed === benchWindow {
            inputTrace.setObserveLatest(visible)
            diagnostics.active = visible
        } else if changed === window {
            if visible { submittedFaces = [nil, nil] }
            renderPanels()
        }
    }

    @objc func toggleRegionWrites(_ sender: NSButton) {
        panels.setRegionWrites(sender.state == .on)
        submittedFaces = [nil, nil]
        renderPanels()
    }

    func refreshPanels(continuous: Bool = false) {
        guard benchTimer == nil else { return }
        wantedFaces = liveFaces
        takeTick?.cancel()
        takeTick = nil
        var next: TimeInterval?
        if let take, take.state == "count-in", let anchor = take.anchorNs {
            let elapsed = max(0, Double(DispatchTime.now().uptimeNanoseconds) - (Double(anchor) + (controls.clockOffset ?? 0))) / 1e9
            let numerator = max(1, take.numerator ?? 4)
            let rate = max(1, live.tempo) / 60 * Double(numerator) / max(0.01, take.bar)   // beats per second
            let ticks = Int(elapsed * rate)
            let beat = ticks % numerator + 1
            wantedFaces[1] = .takeCue(title: "Count-in · Bar \(ticks / numerator + 1)", value: "\(beat) / \(numerator)",
                                     recording: false, accentBeat: beat == numerator)
            // Redraw right on the next beat instead of polling.
            next = Double(ticks + 1) / rate - elapsed + 0.002
        } else if live.recordCueUntil > ProcessInfo.processInfo.systemUptime {
            wantedFaces[1] = .takeCue(title: "● Recording", value: live.recordCuePosition, recording: true, accentBeat: false)
            next = live.recordCueUntil - ProcessInfo.processInfo.systemUptime + 0.002
        } else {
            live.recordCueUntil = 0
        }
        if let next {
            let tick = DispatchWorkItem { [weak self] in
                self?.takeTick = nil
                // Not continuous: the 33 ms render throttle must not hold back a beat change.
                self?.refreshPanels(continuous: false)
            }
            takeTick = tick
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0.005, next), execute: tick)
        }
        renderPanels(continuous: continuous)
    }

    func renderPanels(continuous: Bool = false) {
        let preview = previewVisible
        let visible = preview || panelReady
        timeline.active = visible && livePlaying && benchTimer == nil && wantedFaces.contains { face in
            switch face {
            case let .clipView(view, _, _, _, _, _): return view?.playing == true
            case let .controls(page, _, _):
                return (page.pageMode == .arrange && page.arrange?.playing == true)
                    || (page.playheadClock?.playing == true && (
                        (page.workspace == "Events" && page.picture != nil) ||
                        (page.workspace == "Automation" && (page.picture?.count ?? 0) > 3)
                    ))
            case .patternHUD: return looper.playing == true
            default: return false
            }
        }
        updateWaitingAnimation(visible: visible)
        guard visible else { return }
        submitPanels(continuous: continuous, preview: preview)
    }

    private func updateWaitingAnimation(visible: Bool) {
        let animating = visible && wantedFaces.contains(where: {
            if case .waiting(_, .some) = $0 { return true }
            return false
        })
        if !animating {
            waitingTick?.cancel()
            waitingTick = nil
            // Live is connected: give back the decoded frames until it disconnects again.
            WaitingAnimation.release()
        } else if WaitingAnimation.current == nil {
            WaitingAnimation.preload { [weak self] in self?.renderPanels(continuous: true) }
        }
        if animating, let animation = WaitingAnimation.current {
            let sample = animation.sample(at: ProcessInfo.processInfo.systemUptime)
            for panel in wantedFaces.indices {
                if case let .waiting(message, .some) = wantedFaces[panel] {
                    wantedFaces[panel] = .waiting(message, frame: sample.frame)
                }
            }
            if waitingTick == nil {
                let tick = DispatchWorkItem { [weak self] in
                    self?.waitingTick = nil
                    self?.renderPanels(continuous: true)
                }
                waitingTick = tick
                DispatchQueue.main.asyncAfter(deadline: .now() + sample.remaining, execute: tick)
            }
        }
    }

    private func submitPanels(continuous: Bool, preview: Bool) {
        let changed = wantedFaces.indices.filter { !wantedFaces[$0].rendersSame(as: submittedFaces[$0]) }
        guard !changed.isEmpty else { return }
        let playheadOnly = changed.allSatisfy { wantedFaces[$0].movesOnlyPlayhead(after: submittedFaces[$0]) }
        if !continuous && !playheadOnly { urgentRender = true }
        guard !renderPending else { return }
        if !urgentRender && DispatchTime.now() < nextRender {
            if scheduledRender == nil {
                let work = DispatchWorkItem { [weak self] in
                    self?.scheduledRender = nil
                    self?.renderPanels(continuous: true)
                }
                scheduledRender = work
                DispatchQueue.main.asyncAfter(deadline: nextRender, execute: work)
            }
            return
        }
        scheduledRender?.cancel()
        scheduledRender = nil
        urgentRender = false
        renderPending = true
        // Playhead steps redraw tiny strips/cells so they glide at 60 Hz without beating against the 16.67 ms timer.
        nextRender = .now() + .milliseconds(playheadOnly ? 12 : 33)
        let faces = wantedFaces
        let sendToHardware = panelReady
        for panel in changed {
            submittedFaces[panel] = faces[panel]
            if sendToHardware { inputTrace.record(.frameQueued, panel, 1, captureOnly: true) }
        }
        let probe = liveBenchmark?.activeInput
        renderQueue.async {
            var images = [(Int, CGImage)]()
            // Both displays often show the same face (Waiting for Live): draw and convert it once.
            let mirrored = changed == [0, 1] && faces[0] == faces[1]
            let mirroredBefore = mirrored && self.drawnFaces[0] == self.drawnFaces[1] && self.pixelsValid[1]
            var firstRegions: [MK3DisplayProtocol.DirtyRect]?
            for panel in changed {
                let written: ((UInt64) -> Void)? = probe.map { input in
                    { [weak host = self] time in host?.liveBenchmark?.record("usb\(panel)", at: time, input: input) }
                }
                let canvas = self.canvases[panel]
                if mirrored, panel == 1, let source = self.canvases[0].data, let target = canvas.data {
                    memcpy(target, source, canvas.bytesPerRow * canvas.height)
                    self.drawnFaces[1] = faces[1]
                    if sendToHardware {
                        self.pixels[1] = self.pixels[0]
                        self.pixelsValid[1] = true
                        // Same dirty regions only if this display showed what the other did before.
                        let regions = mirroredBefore ? firstRegions : nil
                        if regions?.isEmpty != true {
                            self.panels.send(display: 1, pixels565: self.pixels[1], dirtyRegions: regions, written: written)
                        }
                    } else {
                        self.pixelsValid[1] = false
                    }
                    if preview, let image = images.first(where: { $0.0 == 0 })?.1 { images.append((1, image)) }
                    continue
                }
                let dirtyRegions = faces[panel].renderDirtyRegions(into: canvas, replacing: self.drawnFaces[panel])
                self.drawnFaces[panel] = faces[panel]
                if sendToHardware {
                    let syncFull = !self.pixelsValid[panel]
                    if panel == 0 { firstRegions = syncFull ? nil : dirtyRegions }
                    if syncFull {
                        MK3DisplayProtocol.rgb565(from: canvas, rows: 0..<canvas.height, into: &self.pixels[panel])
                        self.pixelsValid[panel] = true
                        self.panels.send(display: panel, pixels565: self.pixels[panel], dirtyRegions: nil, written: written)
                    } else if !dirtyRegions.isEmpty {
                        Self.convertRows(canvas, dirtyRegions, into: &self.pixels[panel])
                        self.panels.send(display: panel, pixels565: self.pixels[panel], dirtyRegions: dirtyRegions, written: written)
                    }
                } else {
                    self.pixelsValid[panel] = false
                }
                if preview, let image = canvas.makeImage() { images.append((panel, image)) }
            }
            let completed = images
            let rendered = probe != nil ? DispatchTime.now().uptimeNanoseconds : 0
            DispatchQueue.main.async {
                self.liveBenchmark?.record("rendered", at: rendered, input: probe)
                if self.previewVisible {
                    for (panel, image) in completed {
                        let frame = NSImage(cgImage: image, size: NSSize(width: 480, height: 272))
                        self.device.mirror(panel, frame)
                    }
                }
                self.renderPending = false
                self.renderPanels(continuous: !self.urgentRender)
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

    @objc func toggleCapture() {
        if device.stopGuide() { return }
        captureButton.title = inputTrace.toggle(velocity: captureVelocity) ? "Stop Capture" : "Start Capture"
        device.updateCaptureGuidance()
    }

    @objc func exportDiagnostics(_ sender: Any?) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "MK3 Live diagnostics.json"
        panel.beginSheetModal(for: (sender as? NSView)?.window ?? NSApp.keyWindow ?? window) { result in
            guard result == .OK, let url = panel.url else { return }
            let report: [String: Any] = ["versions": self.linkVersion.stringValue, "midi": self.route.stringValue,
                "input": self.status.stringValue, "panels": self.screens.stringValue, "rate": self.rate.stringValue,
                "live": self.session == nil ? (self.bridgeError ?? "Waiting for Live") : self.liveStatus.stringValue, "page": self.controls.page?.mode ?? "Drum",
                "commandTimings": self.commandTimings, "lastPanelWriteNs": self.frameTimes,
                "clockOffsetNs": self.controls.clockOffset.map { $0 as Any } ?? NSNull(),
                "timer_ms": self.timing, "captured_samples": self.inputTrace.counts.count, "capture_full": self.inputTrace.counts.full,
                "system": ProcessInfo.processInfo.operatingSystemVersionString]
            do { try JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted,.sortedKeys]).write(to: url, options: .atomic) }
            catch { self.status.stringValue = error.localizedDescription }
        }
    }

    @objc func exportTrace(_ sender: Any?) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "mk3-input.tsv"
        panel.beginSheetModal(for: (sender as? NSView)?.window ?? NSApp.keyWindow ?? window) { result in
            guard result == .OK, let url = panel.url else { return }
            do { try InputTrace.write(self.inputTrace.captured, to: url) }
            catch { self.status.stringValue = error.localizedDescription }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    func applicationWillTerminate(_ note: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        session = nil
        NotificationCenter.default.removeObserver(self)
        hardwarePresence.stop()
        bridge?.stop()
        stopInput()
        inputTrace.finishAndWait()
        verification.finishAndWait()
        midi = nil
        if lockFD >= 0 { close(lockFD) }
    }
}

if CommandLine.arguments.dropFirst().first == "--pigments-tool" {
    PigmentsCLI.run(Array(CommandLine.arguments.dropFirst()))
    exit(0)
}

let app = NSApplication.shared
let host = Host()
app.setActivationPolicy(.regular)
app.delegate = host
app.run()
