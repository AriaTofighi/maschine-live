import AppKit
import PadKit
import MK3Kit

/// The on-screen MK3. It plays like the hardware and mirrors its lights and screens; in check mode it
/// shows which controls have been verified, with an inspector beside it.
final class DeviceSurface: NSObject, HardwareKeyActor {
    private weak var owner: Host?
    /// The faceplate and, in check mode, the inspector.
    let view = NSView()
    let stage = FaceplateStage()
    private let side = NSVisualEffectView()
    private let divider = NSBox()
    private var lastLights = MK3LEDFrame()
    private var lightsPending = false
    private var latched = Set<MK3Button>()
    private var dragRemainder = [HardwareControl: CGFloat]()
    /// Shows verification evidence and inspects controls instead of playing them.
    var checking = false {
        didSet {
            guard checking != oldValue else { return }
            if checking {
                historyLoaded = false
                readCaptures()
            } else {
                stopGuide()
                applyLights(lastLights)
            }
            refresh()
        }
    }
    var performing: Bool { !checking }
    private var board: FaceplateView { stage.plate }
    let layerChoice = NSSegmentedControl(labels: ["Input", "MIDI", "Live"], trackingMode: .selectOne, target: nil, action: nil)
    let capture = NSButton()
    private let summary = Text.label("", size: 11, color: Theme.secondaryText)
    private let name = Text.label("", size: 17, weight: .semibold)
    private let instruction = Text.caption()
    private let latestResult = Text.label("", size: 11, color: Theme.tertiaryText)
    private let inputValue = Text.label()
    private let midiValue = Text.label()
    private let liveValue = Text.label()
    private var midiRow: NSGridRow!
    private let details = NSTextView.scrollableTextView()
    private var detail: NSTextView { details.documentView as! NSTextView }
    private let permission = NSButton()
    private let observe = NSButton()
    private let reveal = NSButton()
    private var buttons = [HardwareControl: HardwareKey]()
    private var names = [HardwareControl: String]()
    private var controlOrder = [HardwareControl]()
    private lazy var guideTimer = MainLoopTimer(every: 0.1) { [weak self] in self?.pollGuide() }
    private var guide: CaptureEvidence?
    private var sampleOffset = 0
    private var historyLoaded = false
    private var saving: URL?
    private var captureError: String?
    private var selected = HardwareControl.pad(12)
    private let reader = DispatchQueue(label: "mk3live.verification-reader", qos: .utility)
    // The reader owns the file index. Saved captures have unique, immutable names.
    private var filesRead = Set<String>()
    private var accumulated = CaptureVerification()
    private var newestFile: URL?
    private var newestEvidence = [HardwareControl: InputProof]()
    private var latest: [HardwareControl: InputProof]?
    private var proof = CaptureVerification()
    private var captureCount = 0
    private var readStatus = ""

    init(host: Host) {
        self.owner = host
        super.init()
        layerChoice.selectedSegment = 0
        layerChoice.target = self
        layerChoice.action = #selector(changeLayer)
        layerChoice.segmentDistribution = .fillEqually
        layerChoice.setToolTip("Hardware input", forSegment: 0)
        layerChoice.setToolTip("Host MIDI output", forSegment: 1)
        layerChoice.setToolTip("Confirmed in Ableton Live", forSegment: 2)
        layerChoice.widthAnchor.constraint(equalToConstant: 210).isActive = true
        capture.title = "Start Capture"
        capture.image = NSImage(systemSymbolName: "record.circle", accessibilityDescription: nil)
        capture.imagePosition = .imageLeading
        capture.bezelStyle = .toolbar
        capture.target = self
        capture.action = #selector(toggleCapture)

        permission.title = "Open Input Monitoring…"
        permission.target = self
        permission.action = #selector(openInputSettings)
        permission.bezelStyle = .push
        permission.controlSize = .small
        permission.isHidden = true
        observe.title = "Log Observation…"
        observe.target = self
        observe.action = #selector(logObservation)
        observe.bezelStyle = .push
        observe.toolTip = "Note what changed in Live"
        reveal.title = "Show in Finder"
        reveal.image = NSImage(systemSymbolName: "folder", accessibilityDescription: "Show in Finder")
        reveal.imagePosition = .imageOnly
        reveal.toolTip = "Show capture in Finder"
        reveal.target = self
        reveal.action = #selector(revealCapture)
        reveal.bezelStyle = .push
        instruction.identifier = NSUserInterfaceItemIdentifier("gestureInstructions")
        instruction.preferredMaxLayoutWidth = 228
        latestResult.identifier = NSUserInterfaceItemIdentifier("captureResult")
        latestResult.lineBreakMode = .byWordWrapping
        latestResult.maximumNumberOfLines = 2
        latestResult.preferredMaxLayoutWidth = 228
        detail.isEditable = false
        detail.drawsBackground = false
        detail.font = .systemFont(ofSize: 11)
        detail.textColor = Theme.secondaryText
        detail.textContainerInset = .zero
        details.hasVerticalScroller = true
        details.autohidesScrollers = true
        details.drawsBackground = false
        details.borderType = .noBorder

        func label(_ text: String) -> NSTextField { Text.label(text, color: Theme.secondaryText) }
        for value in [inputValue, midiValue, liveValue] { value.alignment = .right }
        let grid = NSGridView(views: [[label("Input"), inputValue], [label("MIDI"), midiValue], [label("Live"), liveValue]])
        grid.rowSpacing = 8
        grid.column(at: 1).xPlacement = .trailing
        midiRow = grid.row(at: 1)

        let actions = Controls.hstack([observe, reveal], spacing: 8)
        observe.setContentHuggingPriority(.init(1), for: .horizontal)
        let inspector = NSStackView(views: [name, instruction, permission, Hairline(), grid, latestResult, details])
        inspector.orientation = .vertical
        inspector.alignment = .leading
        inspector.spacing = 10
        inspector.setCustomSpacing(6, after: name)
        inspector.setCustomSpacing(14, after: permission)
        inspector.setCustomSpacing(14, after: grid)
        let footer = NSStackView(views: [actions, summary])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 12
        side.material = .sidebar
        side.blendingMode = .behindWindow
        side.translatesAutoresizingMaskIntoConstraints = false
        for stack in [inspector, footer] {
            stack.translatesAutoresizingMaskIntoConstraints = false
            side.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.leadingAnchor.constraint(equalTo: side.leadingAnchor, constant: 16),
                stack.trailingAnchor.constraint(equalTo: side.trailingAnchor, constant: -16)
            ])
        }
        for view in [instruction, grid, latestResult, details, actions] as [NSView] {
            view.widthAnchor.constraint(equalTo: inspector.widthAnchor).isActive = true
        }
        NSLayoutConstraint.activate([
            inspector.topAnchor.constraint(equalTo: side.topAnchor, constant: 20),
            footer.bottomAnchor.constraint(equalTo: side.bottomAnchor, constant: -14),
            inspector.bottomAnchor.constraint(lessThanOrEqualTo: footer.topAnchor, constant: -12),
            details.heightAnchor.constraint(lessThanOrEqualToConstant: 220)
        ])

        buildBoard()
        divider.boxType = .separator
        for view in [stage, divider, side] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            self.view.addSubview(view)
        }
        view.wantsLayer = true
        view.layer?.masksToBounds = true
        sideOffset = side.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: Self.inspectorWidth + 1)
        NSLayoutConstraint.activate([
            sideOffset,
            stage.trailingAnchor.constraint(equalTo: divider.leadingAnchor),
            stage.topAnchor.constraint(equalTo: view.topAnchor),
            stage.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stage.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            divider.topAnchor.constraint(equalTo: view.topAnchor),
            divider.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.trailingAnchor.constraint(equalTo: side.leadingAnchor),
            side.topAnchor.constraint(equalTo: view.topAnchor),
            side.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            side.widthAnchor.constraint(equalToConstant: Self.inspectorWidth)
        ])
        side.isHidden = true
        divider.isHidden = true
    }

    static let inspectorWidth: CGFloat = 260
    /// The running expand, collapse or inspector animation.
    var morph: Morph?
    private var sideOffset: NSLayoutConstraint!

    /// How far the inspector has slid in from the right edge: 0 is out of sight, 1 is fully shown.
    var inspectorReveal: CGFloat = 0 {
        didSet {
            guard inspectorReveal != oldValue else { return }
            sideOffset.constant = (Self.inspectorWidth + 1) * (1 - inspectorReveal)
            side.isHidden = inspectorReveal == 0
            divider.isHidden = inspectorReveal == 0
            view.layoutSubtreeIfNeeded()
        }
    }

    /// The menu a right-click on either drawn screen opens.
    func setScreenMenu(_ menu: NSMenu?) {
        board.screens.forEach { $0.menu = menu }
    }

    /// Shows the current hardware display frame on the drawn screens.
    func mirror(_ panel: Int, _ image: NSImage?) {
        guard board.screens.indices.contains(panel) else { return }
        board.screens[panel].image = image
    }

    func readCaptures(afterSaving file: URL? = nil) {
        guard let directory = owner?.inputTrace.directory else { return }
        reader.async { [self] in
            var errors = [String]()
            do {
                let urls = try FileManager.default.contentsOfDirectory(at: directory,
                                                                       includingPropertiesForKeys: nil)
                if !filesRead.isSubset(of: Set(urls.map(\.lastPathComponent))) {
                    accumulated = CaptureVerification()
                    filesRead.removeAll()
                    newestFile = nil
                    newestEvidence.removeAll()
                }
                for file in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
                    where file.pathExtension == "tsv" && !filesRead.contains(file.lastPathComponent) {
                    do {
                        let input = try accumulated.include(String(contentsOf: file, encoding: .utf8), file: file)
                        if file.lastPathComponent >= (newestFile?.lastPathComponent ?? "") {
                            newestFile = file
                            newestEvidence = input
                        }
                        filesRead.insert(file.lastPathComponent)
                    } catch { errors.append(file.lastPathComponent) }
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {}
            catch { errors.append(error.localizedDescription) }
            let snapshot = accumulated, loaded = filesRead
            let last = newestFile == nil ? nil : newestEvidence
            let status = errors.isEmpty ? "" : "  ·  Couldn’t read " + errors.joined(separator: ", ")
            DispatchQueue.main.async {
                self.latest = last
                self.proof = snapshot
                self.captureCount = loaded.count
                self.historyLoaded = true
                self.readStatus = status
                if let file, !loaded.contains(file.lastPathComponent),
                   self.saving == file || (self.guide != nil && self.owner?.inputTrace.file == file) {
                    self.stopGuide()
                    self.saving = nil
                    self.captureError = "Couldn’t read the saved capture."
                }
                self.advanceGuide()
                if let saving = self.saving, loaded.contains(saving.lastPathComponent) { self.saving = nil }
                // Resume a full buffer after its gestures have made it into the saved checklist.
                if self.guide != nil, let trace = self.owner?.inputTrace, trace.counts.full,
                   let file = trace.file, loaded.contains(file.lastPathComponent) {
                    self.startGuide()
                }
                self.refresh()
            }
        }
    }

    func showError(_ error: Error) {
        captureError = error.localizedDescription
        updateCaptureGuidance()
    }

    func captureSaveFailed(_ error: Error) {
        stopGuide()
        saving = nil
        showError(error)
    }

    private func startGuide() {
        guard let host = owner else { return }
        captureError = nil
        guide = CaptureEvidence()
        sampleOffset = 0
        host.inputTrace.start(velocity: host.velocityMode.rawValue)
        guideTimer.active = true
        host.captureButton.title = "Stop Capture"
        advanceGuide()
        refresh()
    }

    @discardableResult
    func stopGuide() -> Bool {
        guard guide != nil, let host = owner else { return false }
        guideTimer.active = false
        guide = nil
        saving = host.inputTrace.file
        host.inputTrace.stop()
        host.captureButton.title = "Start Capture"
        refresh()
        return true
    }

    private func inputComplete(_ control: HardwareControl) -> Bool {
        proof.controls[control]?.complete == true || guide?.evidence[control]?.complete == true
    }

    private func advanceGuide() {
        guard guide != nil, historyLoaded else { return }
        if let next = controlOrder.first(where: { !inputComplete($0) }) {
            selected = next
        } else {
            stopGuide()
        }
    }

    func pollGuide() {
        guard guide != nil, let host = owner else { return }
        let rows = host.inputTrace.samples(since: sampleOffset)
        guard !rows.isEmpty else { return }
        let previous = guide?.evidence
        for row in rows {
            guide?.record(row.kind, index: row.index, value: row.value, span: row.span, time: row.time)
        }
        sampleOffset += rows.count
        if previous != guide?.evidence || host.inputTrace.counts.full {
            advanceGuide()
            refresh()
        }
    }

    func updateCaptureGuidance() {
        guard let host = owner else { return }
        if guide != nil && (!host.inputStarted || !host.mk3Connected) { stopGuide() }
        let active = host.inputTrace.isActive || guide != nil
        let control = names[selected] ?? selected.key
        capture.title = active ? "Stop Capture" : "Start Capture"
        capture.image = NSImage(systemSymbolName: active ? "stop.circle.fill" : "record.circle", accessibilityDescription: nil)
        capture.contentTintColor = active ? .systemRed : nil
        capture.isEnabled = active || (saving == nil && host.inputStarted && host.mk3Connected)
        capture.toolTip = layerChoice.selectedSegment == 0 && !active
            ? "Follow the highlighted controls or use them in any order." : nil
        permission.isHidden = host.inputStarted || host.inputNotice.stringValue.isEmpty
        if !host.inputStarted {
            instruction.stringValue = host.inputNotice.stringValue.isEmpty ? "Turn on MK3 input." : host.inputNotice.stringValue
        } else if !host.mk3Connected {
            instruction.stringValue = "Waiting for the MK3…"
        } else if saving != nil || (guide != nil && host.inputTrace.counts.full) {
            instruction.stringValue = "Saving capture…"
        } else if guide != nil && !historyLoaded {
            instruction.stringValue = "Reading saved captures…"
        } else if layerChoice.selectedSegment == 0 && !active && controlOrder.allSatisfy(inputComplete) {
            instruction.stringValue = "All hardware inputs verified."
        } else {
            instruction.stringValue = selected.gesture(named: control)
        }
        instruction.textColor = host.inputStarted && host.mk3Connected ? Theme.secondaryText : .systemYellow
        if let captureError { latestResult.stringValue = captureError }
        else if guide != nil { latestResult.stringValue = "Follow the highlight or use controls in any order." }
        else if let latest {
            if latest[selected]?.complete == true { latestResult.stringValue = "Last capture: complete" }
            else if latest[selected]?.seen == true { latestResult.stringValue = "Last capture: partial" }
            else if latest.values.contains(where: { $0.seen }) { latestResult.stringValue = "Last capture: not this control" }
            else { latestResult.stringValue = "Last capture: no input" }
        } else { latestResult.stringValue = "" }
        latestResult.isHidden = latestResult.stringValue.isEmpty
    }

    @objc private func openInputSettings() { NSWorkspace.shared.open(MK3InputMonitoringAccess.settingsURL) }

    @objc private func toggleCapture() {
        guard let host = owner else { return }
        if stopGuide() { return }
        captureError = nil
        if layerChoice.selectedSegment == 0 && !host.inputTrace.isActive && !controlOrder.allSatisfy(inputComplete) {
            startGuide()
        } else { host.toggleCapture() }
    }

    @objc private func changeLayer() {
        stopGuide()
        refresh()
    }
    @objc private func selectControl(_ sender: NSButton) {
        guard guide == nil, let control = buttons.first(where: { $0.value === sender })?.key else { return }
        selected = control
        refresh()
    }

    private var selectedFile: URL? {
        let info = proof.controls[selected]
        return layerChoice.selectedSegment == 1 ? info?.midiFile : info?.inputFile
    }

    @objc private func revealCapture() {
        if let file = selectedFile { NSWorkspace.shared.activateFileViewerSelecting([file]) }
    }

    @objc private func logObservation() {
        guard let host = owner else { return }
        let control = selected, page = host.controls.page?.mode ?? "Drum"
        let alert = NSAlert()
        alert.messageText = "What changed in Ableton Live?"
        alert.informativeText = "\(names[control] ?? control.key) · \(page)"
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 330, height: 24))
        field.placeholderString = "e.g. Recorded MIDI note 36 on the Drums track"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard let window = view.window else { return }
        alert.beginSheetModal(for: window) { response in
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if response == .alertFirstButtonReturn && !text.isEmpty {
                host.recordLiveCheck(control.key, page: page, action: text, observed: true)
            }
        }
    }

    private var tooltipKey: String?

    /// Hovering a faceplate control says what it does in Live on this page; D1–D8 read the page's own labels.
    func updateTooltips(page: String, softLabels: [String], arranger: Bool = false) {
        let key = "\(page)|\(arranger)|" + softLabels.joined(separator: "|")
        guard key != tooltipKey else { return }
        tooltipKey = key
        let soft: [MK3Button] = [.d1, .d2, .d3, .d4, .d5, .d6, .d7, .d8]
        for (control, view) in buttons {
            let name = names[control] ?? control.key
            var tip: String?
            if case .button(let b) = control, let i = soft.firstIndex(of: b) {
                tip = i < softLabels.count && !softLabels[i].isEmpty ? softLabels[i] : nil
            } else {
                tip = ButtonGuide.tooltip(for: control, page: page, arranger: arranger)
            }
            view.toolTip = tip.map { name + " — " + $0 } ?? name
        }
    }

    func setPadLabels(_ labels: [String]) {
        for hid in 0..<16 {
            buttons[.pad(hid)]?.playableLegend = labels.indices.contains(hid) ? labels[hid] : ""
        }
    }

    func setShiftHighlight(_ active: Bool) {
        for (control, key) in buttons {
            if case .pad = control { key.shiftHighlighted = active }
        }
    }

    func refresh() {
        guard checking else {
            for button in buttons.values { button.selected = false }
            applyLights(lastLights)
            return
        }
        guard let host = owner else { return }
        updateCaptureGuidance()
        let layer = layerChoice.selectedSegment
        let verified = Set(host.verifiedChecks.map(\.control))
        let tint: NSColor = [NSColor.white, .systemTeal, .systemGreen][layer]
        let padTint: NSColor = [NSColor(srgbRed: 0.72, green: 0.84, blue: 1, alpha: 1), .systemTeal, .systemGreen][layer]
        var count = 0, partials = 0
        for (key, button) in buttons {
            let info = proof.controls[key]
            let complete = [inputComplete(key), info?.note != nil, verified.contains(key.key)][layer]
            let partial = layer == 0 && !complete && (info?.seen == true || guide?.evidence[key]?.seen == true)
            if complete { count += 1 }
            if partial { partials += 1 }
            button.show(complete ? .on : partial ? .partial : .off, tint: { if case .pad = key { return padTint }; return tint }())
            button.selected = key == selected
            button.needsDisplay = true
            button.setAccessibilityLabel("\(names[key] ?? key.key), \(complete ? "verified" : partial ? "partial" : "untested")")
        }
        let total = layer == 1 ? 16 : buttons.count
        let line = NSMutableAttributedString()
        let font = NSFont.systemFont(ofSize: 11)
        func add(_ text: String, _ color: NSColor) {
            line.append(NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]))
        }
        add("● ", tint); add("\(count) of \(total)", Theme.secondaryText)
        if layer == 0 { add("   ● ", Theme.accent); add("\(partials) partial", Theme.secondaryText) }
        add("   \(captureCount) capture\(captureCount == 1 ? "" : "s")" + readStatus, Theme.tertiaryText)
        summary.attributedStringValue = line

        let info = proof.controls[selected]
        name.stringValue = names[selected] ?? selected.key
        func mark(_ text: String, _ color: NSColor) -> NSAttributedString {
            NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: color])
        }
        inputValue.attributedStringValue = inputComplete(selected) ? mark("Complete", .systemGreen)
            : (info?.seen == true || guide?.evidence[selected]?.seen == true) ? mark("Partial", Theme.accent) : mark("—", Theme.tertiaryText)
        if case .pad = selected { midiRow.isHidden = false } else { midiRow.isHidden = true }
        if let note = info?.note {
            midiValue.attributedStringValue = mark(info?.attributed == true ? "Note \(note)" : "Note \(note) · inferred", .systemGreen)
            midiValue.toolTip = info?.attributed == true ? nil : "Matched by the default note map in an older capture"
        } else { midiValue.attributedStringValue = mark("—", Theme.tertiaryText) }
        let checks = host.verifiedChecks.filter { $0.control == selected.key }
        if let last = checks.last {
            liveValue.attributedStringValue = mark(last.observed ? "Observed" : "Confirmed", .systemGreen)
        } else {
            liveValue.attributedStringValue = mark(selected == .button(.mute) ? "Unassigned" : "—", Theme.tertiaryText)
        }
        var lines = checks.reversed().map {
            "\($0.page) · \($0.action)\n\($0.date.formatted(date: .abbreviated, time: .shortened))"
        }
        if let error = host.verificationError { lines.append(error.localizedDescription) }
        detail.string = lines.joined(separator: "\n\n")
        detail.scrollToBeginningOfDocument(nil)
        details.isHidden = lines.isEmpty
        reveal.isEnabled = selectedFile != nil
        observe.isEnabled = info?.complete == true
    }

    // MARK: Hardware lights

    /// Coalesces LED updates to one redraw per run-loop turn.
    private var pendingLights: MK3LEDFrame?

    func scheduleLights(_ frame: MK3LEDFrame? = nil) {
        pendingLights = frame
        guard !lightsPending else { return }
        lightsPending = true
        DispatchQueue.main.async { [weak self] in
            guard let self, let host = self.owner else { return }
            self.lightsPending = false
            self.lastLights = self.pendingLights ?? host.ledFrame()
            self.pendingLights = nil
            if !self.checking { self.applyLights(self.lastLights) }
        }
    }

    private static let hues: [CGFloat] = [0, 0.0, 0.055, 0.085, 0.12, 0.15, 0.22, 0.33, 0.42, 0.5, 0.47, 0.6, 0.7, 0.75, 0.79, 0.86, 0.93]

    /// The colour an indexed LED byte shows: colour group × 4 + brightness.
    static func indexedColor(_ byte: UInt8) -> (NSColor, CGFloat)? {
        let group = Int(byte) / 4, level = Int(byte) % 4
        guard group > 0 else { return nil }
        let base = group >= 17 ? NSColor(white: 0.95, alpha: 1)
            : NSColor(hue: hues[group], saturation: 0.78, brightness: 1, alpha: 1)
        let strength: CGFloat = [0.28, 0.42, 1, 1][level]
        return (base.blended(withFraction: 1 - strength, of: NSColor(white: 0.13, alpha: 1))!, strength)
    }

    private func applyLights(_ frame: MK3LEDFrame) {
        let buttonsReport = frame.report80, pads = frame.report81
        for (control, key) in buttons {
            switch control {
            case .pad(let i):
                if let (color, strength) = Self.indexedColor(pads[26 + i]) { key.show(.on, tint: color, bloom: strength) }
                else { key.show(.off) }
            case .button(let b):
                if let addr = b.whiteLEDAddr {
                    let level = CGFloat(buttonsReport[addr]) / 63
                    if level > 0 { key.show(.on, tint: NSColor(white: 0.42 + 0.58 * level, alpha: 1), bloom: level) }
                    else { key.show(.off) }
                } else if let addr = b.indexedLEDAddr, let (color, strength) = Self.indexedColor(buttonsReport[addr]) {
                    key.show(.on, tint: color, bloom: strength)
                } else { key.show(.off) }
            default: key.show(.off)
            }
        }
    }

    // MARK: Playing the faceplate

    /// Shows a physical press on the drawn control.
    func press(_ control: HardwareControl, down: Bool) {
        if down, case .button(let b) = control, b == .pattern || b == .events {
            // The hardware now owns the gesture, including its release.
            releaseMenuLatch()
        }
        buttons[control]?.pressed = down
    }

    /// Turns the drawn knob as the physical one moves.
    func turn(_ control: HardwareControl, delta: Int, span: Int) {
        guard let key = buttons[control], span > 0 else { return }
        key.angle = min(2.4, max(-2.4, key.angle + CGFloat(delta) / CGFloat(span) * 4.8))
    }

    private static let latching: Set<MK3Button> = [.shift, .select, .erase, .swing]

    func began(_ key: HardwareKey) {
        guard let host = owner else { return }
        guard let control = key.control else { return }
        switch control {
        case .pad(let i): host.samplePad(i, pressure: 3273)
        case .button(let b) where b == .pattern || b == .events:
            // A second click closes the pinned menu on mouse-up, without starting a new tap.
            if latched.contains(b) { return }
            releaseMenuLatch()
            host.handleButton(b, down: true)
        case .button(let b) where Self.latching.contains(b):
            let on = !latched.contains(b)
            if on { latched.insert(b) } else { latched.remove(b) }
            host.handleButton(b, down: on)
        case .button(let b): host.handleButton(b, down: true)
        case .knob(let i) where i < 8:
            if let touch = MK3Button.allCases.first(where: { $0.knobTouchIndex == i }) { host.handleButton(touch, down: true) }
        case .encoder: host.handleButton(.navTouch, down: true)
        default: break
        }
    }

    func dragged(_ key: HardwareKey, by points: CGFloat) {
        guard let host = owner else { return }
        guard let control = key.control else { return }
        let target: HardwareControl
        switch control {
        case .knob(let i) where i < 8: target = control; _ = i
        case .button(let b) where b.knobTouchIndex != nil: target = .knob(b.knobTouchIndex!)
        case .encoder, .button(.navTouch): target = .encoder
        default: return
        }
        let total = (dragRemainder[target] ?? 0) + points
        if target == .encoder {
            let steps = Int(total / 14)
            dragRemainder[target] = total - CGFloat(steps) * 14
            if steps != 0 {
                host.controls.axis(steps)
                buttons[.encoder]?.angle += CGFloat(steps) * 0.3
            }
        } else if case .knob(let i) = target {
            let delta = Int(total)
            dragRemainder[target] = total - CGFloat(delta)
            if delta != 0 {
                host.turnKnob(i, delta: delta, span: 256)
                turn(target, delta: delta, span: 256)
            }
        }
    }

    func ended(_ key: HardwareKey) {
        guard let host = owner else { return }
        guard let control = key.control else { return }
        dragRemainder[control] = nil
        switch control {
        case .pad(let i): host.samplePad(i, pressure: 0)
        case .button(let b) where b == .pattern || b == .events:
            if latched.remove(b) == nil && host.controls.canLatchMenu(b) {
                latched.insert(b)
                key.pressed = true
            } else {
                key.pressed = false
                host.handleButton(b, down: false)
            }
        case .button(let b) where Self.latching.contains(b): break
        case .button(let b): host.handleButton(b, down: false)
        case .knob(let i) where i < 8:
            if let touch = MK3Button.allCases.first(where: { $0.knobTouchIndex == i }) { host.handleButton(touch, down: false) }
        case .encoder: host.handleButton(.navTouch, down: false)
        default: break
        }
    }

    private func releaseMenuLatch() {
        guard let menu = latched.remove(.pattern) ?? latched.remove(.events) else { return }
        buttons[.button(menu)]?.pressed = false
        owner?.handleButton(menu, down: false)
    }

    /// Release all on-screen holds before changing sessions or entering verification.
    func releaseLatches() {
        guard let host = owner else { return }
        for b in latched {
            press(.button(b), down: false)
            host.handleButton(b, down: false)
        }
        latched.removeAll()
    }

    // MARK: Faceplate

    @discardableResult
    private func add(_ control: HardwareControl, _ shape: HardwareKey.Shape, legend: String, name: String,
                     _ rect: NSRect) -> HardwareKey {
        let key = HardwareKey(shape, legend: legend, frame: rect)
        key.control = control
        key.actor = self
        key.target = self
        key.action = #selector(selectControl(_:))
        key.toolTip = name
        key.identifier = NSUserInterfaceItemIdentifier(name)
        controlOrder.append(control)
        buttons[control] = key
        names[control] = name
        board.addSubview(key)
        return key
    }

    private func key(_ button: MK3Button, _ name: String, _ rect: NSRect, legend: String? = nil) {
        add(.button(button), .key, legend: legend ?? name.uppercased(), name: name, rect)
    }

    private func buildBoard() {
        let top = FaceplateView.Layout.top
        func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect { NSRect(x: x, y: top + y, width: w, height: h) }
        func circle(_ cx: CGFloat, _ cy: CGFloat, _ radius: CGFloat) -> NSRect {
            NSRect(x: cx - radius, y: top + cy - radius, width: radius * 2, height: radius * 2)
        }

        // Left of the screens: two columns of mode keys.
        let left: [[(MK3Button, String, String?)]] = [
            [(.channelMidi, "Channel", nil), (.plugin, "Plug-in", nil)],
            [(.arranger, "Arranger", nil), (.mixer, "Mixer", nil)],
            [(.browser, "Browser", nil), (.sampling, "Sampling", nil)],
            [(.arrowLeft, "Page Left", "◀"), (.arrowRight, "Page Right", "▶")],
            [(.fileSave, "File", nil), (.settings, "Settings", nil)],
            [(.auto, "Auto", nil), (.macroSet, "Macro", nil)]]
        for (row, items) in left.enumerated() {
            for (col, item) in items.enumerated() {
                key(item.0, item.1, r(22 + CGFloat(col) * 88, 16 + CGFloat(row) * 40, 80, 26), legend: item.2)
            }
        }

        // Screen buttons, screens and the eight touch knobs.
        for i in 0..<8 {
            let x = 214 + CGFloat(i) * 85
            let button = MK3Button.allCases.first { $0.displayButtonIndex == i }!
            let touch = MK3Button.allCases.first { $0.knobTouchIndex == i }!
            add(.button(button), .key, legend: "", name: "Screen Button \(i + 1)", r(x + 4, 16, 77, 22))
            add(.button(touch), .knobTouch, legend: "", name: "Knob \(i + 1) · Touch", circle(x + 42.5, 296, 32))
            add(.knob(i), .knob, legend: "", name: "Knob \(i + 1)", circle(x + 42.5, 296, 23))
        }

        // 4-D encoder: touch ring, turn, push and four tilt directions.
        add(.button(.navTouch), .encoderTouch, legend: "", name: "Encoder · Touch", circle(100, 432, 53))
        add(.encoder, .encoder, legend: "", name: "Encoder · Turn", circle(100, 432, 44))
        add(.button(.navPush), .encoderPush, legend: "", name: "Encoder · Push", circle(100, 432, 16))
        let arrows: [(MK3Button, HardwareKey.Direction, String, CGFloat, CGFloat)] = [
            (.navUp, .up, "Up", 100, 364), (.navDown, .down, "Down", 100, 500),
            (.navLeft, .left, "Left", 32, 432), (.navRight, .right, "Right", 168, 432)]
        for (button, direction, title, cx, cy) in arrows {
            add(.button(button), .arrow(direction), legend: "", name: "Encoder · \(title)", circle(cx, cy, 9))
        }
        for (n, item) in [(MK3Button.volume, "Volume"), (.swing, "Swing"), (.tempo, "Tempo")].enumerated() {
            key(item.0, item.1, r(200, 374 + CGFloat(n) * 40, 80, 30))
        }
        key(.noteRepeat, "Note Repeat", r(296, 374, 150, 52))
        key(.lock, "Lock", r(296, 434, 150, 52))

        // Performance keys, touch strip, groups and transport.
        let perform: [(MK3Button, String)] = [(.pitch, "Pitch"), (.mod, "Mod"), (.performFX, "Perform"), (.notes, "Notes")]
        for (n, item) in perform.enumerated() { key(item.0, item.1, r(22 + CGFloat(n) * 108, 524, 100, 24)) }
        add(.strip, .strip, legend: "", name: "Touch Strip", r(22, 558, 424, 28))
        for i in 0..<8 {
            let group = MK3Button.allCases.first { $0.groupIndex == i }!
            let letter = String(Array("ABCDEFGH")[i])
            key(group, "Group \(letter)", r(22 + CGFloat(i % 4) * 108, 600 + CGFloat(i / 4) * 30, 100, 24), legend: letter)
        }
        let transport: [[(MK3Button, String)]] = [
            [(.restart, "Restart"), (.erase, "Erase"), (.tap, "Tap"), (.follow, "Follow")],
            [(.play, "Play"), (.rec, "Rec"), (.stop, "Stop"), (.shift, "Shift")]]
        for (row, items) in transport.enumerated() {
            for (col, item) in items.enumerated() {
                key(item.0, item.1, r(22 + CGFloat(col) * 108, 668 + CGFloat(row) * 30, 100, 24))
            }
        }

        // Pad mode row, the left column and the 4 × 4 pads.
        key(.fixedVel, "Fixed Vel", r(470, 340, 80, 24))
        for (n, item) in [(MK3Button.padMode, "Pad Mode"), (.keyboard, "Keyboard"), (.chords, "Chords"), (.step, "Step")].enumerated() {
            key(item.0, item.1, r(562 + CGFloat(n) * 84, 340, 76, 24))
        }
        let column: [(MK3Button, String)] = [(.scene, "Scene"), (.pattern, "Pattern"), (.events, "Events"),
                                             (.variation, "Variation"), (.duplicate, "Duplicate"), (.select, "Select"),
                                             (.solo, "Solo"), (.mute, "Mute")]
        for (n, item) in column.enumerated() { key(item.0, item.1, r(470, 382 + CGFloat(n) * 42, 80, 34)) }
        for printed in 1...16 {
            let hid = PadBank.printedIndex(printed - 1)
            add(.pad(hid), .pad, legend: "\(printed)", name: "Pad \(printed)",
                r(562 + CGFloat(hid % 4) * 84, 382 + CGFloat(hid / 4) * 84, 76, 76))
            buttons[.pad(hid)]?.shiftLegend = PadShortcut.forHIDPad(hid)?.shortLabel ?? ""
        }
    }
}
