import AppKit
import PadKit
import MK3Kit

extension NSToolbarItem.Identifier {
    static let capture = NSToolbarItem.Identifier("capture")
    static let layer = NSToolbarItem.Identifier("layer")
}

final class VerificationWindow: NSObject, NSToolbarDelegate {
    private unowned let host: Host
    let window: NSWindow
    private let stage = FaceplateStage()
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
    private var selected = HardwareControl.pad(12)
    private let reader = DispatchQueue(label: "mk3live.verification-reader", qos: .utility)
    // The reader owns the file index. Saved captures have unique, immutable names.
    private var filesRead = Set<URL>()
    private var accumulated = CaptureVerification()
    private var newestFile: URL?
    private var newestEvidence = [HardwareControl: InputProof]()
    private var latest: [HardwareControl: InputProof]?
    private var proof = CaptureVerification()
    private var captureCount = 0
    private var readStatus = ""

    init(host: Host) {
        self.host = host
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Hardware Verification"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentMinSize = NSSize(width: 820, height: 520)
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

        let toolbar = NSToolbar(identifier: "verification")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [.layer]
        window.toolbar = toolbar
        window.toolbarStyle = .unified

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
        let side = NSVisualEffectView()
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
        let backdrop = Backdrop()
        let divider = NSBox()
        divider.boxType = .separator
        for view in [stage, divider, side] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            backdrop.addSubview(view)
        }
        let top = backdrop.safeAreaLayoutGuide.topAnchor
        NSLayoutConstraint.activate([
            stage.topAnchor.constraint(equalTo: top),
            stage.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            stage.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
            stage.trailingAnchor.constraint(equalTo: divider.leadingAnchor),
            divider.topAnchor.constraint(equalTo: top),
            divider.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
            divider.widthAnchor.constraint(equalToConstant: 1),
            divider.trailingAnchor.constraint(equalTo: side.leadingAnchor),
            side.topAnchor.constraint(equalTo: top),
            side.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor),
            side.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            side.widthAnchor.constraint(equalToConstant: 260)
        ])
        window.contentView = backdrop
        if let screen = NSScreen.main?.visibleFrame {
            window.setContentSize(NSSize(width: min(1180, screen.width - 40), height: min(800, screen.height - 40)))
        }
        window.center()
        window.setFrameAutosaveName("MK3HardwareVerification.v2")
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.capture, .flexibleSpace, .layer, .flexibleSpace]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case .capture: item.label = "Capture"; item.view = capture
        case .layer: item.label = "Evidence"; item.view = layerChoice
        default: return nil
        }
        return item
    }

    func show() {
        for (panel, preview) in host.previews.enumerated() { mirror(panel, preview.image) }
        refresh()
        readCaptures()
        window.makeKeyAndOrderFront(nil)
    }

    /// Shows the current hardware display frame on the drawn screens.
    func mirror(_ panel: Int, _ image: NSImage?) {
        guard board.screens.indices.contains(panel) else { return }
        board.screens[panel].image = image
    }

    func readCaptures() {
        reader.async { [self] in
            var errors = [String]()
            do {
                let urls = try FileManager.default.contentsOfDirectory(at: InputTrace.captureDirectory,
                                                                       includingPropertiesForKeys: nil)
                if !filesRead.isSubset(of: Set(urls)) {
                    accumulated = CaptureVerification()
                    filesRead.removeAll()
                    newestFile = nil
                    newestEvidence.removeAll()
                }
                for file in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
                    where file.pathExtension == "tsv" && !filesRead.contains(file) {
                    do {
                        let input = try accumulated.include(String(contentsOf: file, encoding: .utf8), file: file)
                        if file.lastPathComponent >= (newestFile?.lastPathComponent ?? "") {
                            newestFile = file
                            newestEvidence = input
                        }
                        filesRead.insert(file)
                    } catch { errors.append(file.lastPathComponent) }
                }
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {}
            catch { errors.append(error.localizedDescription) }
            let snapshot = accumulated, count = filesRead.count
            let last = newestFile == nil ? nil : newestEvidence
            let status = errors.isEmpty ? "" : "  ·  Couldn’t read " + errors.joined(separator: ", ")
            DispatchQueue.main.async {
                self.latest = last
                self.proof = snapshot
                self.captureCount = count
                self.readStatus = status
                self.refresh()
            }
        }
    }

    func showError(_ error: Error) { latestResult.stringValue = error.localizedDescription }

    func updateCaptureGuidance() {
        let active = host.inputTrace.isActive
        let control = names[selected] ?? selected.key
        capture.title = active ? "Stop Capture" : "Start Capture"
        capture.image = NSImage(systemSymbolName: active ? "stop.circle.fill" : "record.circle", accessibilityDescription: nil)
        capture.contentTintColor = active ? .systemRed : nil
        capture.isEnabled = active || (host.inputStarted && host.mk3Connected)
        permission.isHidden = host.inputStarted || host.inputNotice.stringValue.isEmpty
        if !host.inputStarted {
            instruction.stringValue = host.inputNotice.stringValue.isEmpty ? "Turn on MK3 input." : host.inputNotice.stringValue
        } else if !host.mk3Connected {
            instruction.stringValue = "Waiting for the MK3…"
        } else {
            instruction.stringValue = selected.gesture(named: control)
        }
        instruction.textColor = host.inputStarted && host.mk3Connected ? Theme.secondaryText : .systemYellow
        if let latest {
            if latest[selected]?.complete == true { latestResult.stringValue = "Last capture: complete" }
            else if latest[selected]?.seen == true { latestResult.stringValue = "Last capture: partial" }
            else if latest.values.contains(where: { $0.seen }) { latestResult.stringValue = "Last capture: not this control" }
            else { latestResult.stringValue = "Last capture: no input" }
        } else { latestResult.stringValue = "" }
        latestResult.isHidden = latestResult.stringValue.isEmpty
    }

    @objc private func openInputSettings() { NSWorkspace.shared.open(MK3InputMonitoringAccess.settingsURL) }

    @objc private func toggleCapture() { host.toggleCapture() }
    @objc private func changeLayer() { refresh() }
    @objc private func selectControl(_ sender: NSButton) {
        guard let control = buttons.first(where: { $0.value === sender })?.key else { return }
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
        alert.beginSheetModal(for: window) { response in
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if response == .alertFirstButtonReturn && !text.isEmpty {
                self.host.recordLiveCheck(control.key, page: page, action: text, observed: true)
            }
        }
    }

    func refresh() {
        updateCaptureGuidance()
        let layer = layerChoice.selectedSegment
        let log = host.liveVerification
        let verified = Set(log.checks.map(\.control))
        let tint: NSColor = [NSColor.white, .systemTeal, .systemGreen][layer]
        let padTint: NSColor = [NSColor(srgbRed: 0.72, green: 0.84, blue: 1, alpha: 1), .systemTeal, .systemGreen][layer]
        var count = 0, partials = 0
        for (key, button) in buttons {
            let info = proof.controls[key]
            let complete = [info?.complete == true, info?.note != nil, verified.contains(key.key)][layer]
            let partial = layer == 0 && info?.seen == true && !complete
            if complete { count += 1 }
            if partial { partials += 1 }
            if case .pad = key { button.tint = padTint } else { button.tint = tint }
            button.light = complete ? .on : partial ? .partial : .off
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
        inputValue.attributedStringValue = info?.complete == true ? mark("Complete", .systemGreen)
            : info?.seen == true ? mark("Partial", Theme.accent) : mark("—", Theme.tertiaryText)
        if case .pad = selected { midiRow.isHidden = false } else { midiRow.isHidden = true }
        if let note = info?.note {
            midiValue.attributedStringValue = mark(info?.attributed == true ? "Note \(note)" : "Note \(note) · inferred", .systemGreen)
            midiValue.toolTip = info?.attributed == true ? nil : "Matched by the default note map in an older capture"
        } else { midiValue.attributedStringValue = mark("—", Theme.tertiaryText) }
        let checks = log.checks.filter { $0.control == selected.key }
        if let last = checks.last {
            liveValue.attributedStringValue = mark(last.observed ? "Observed" : "Confirmed", .systemGreen)
        } else {
            liveValue.attributedStringValue = mark(selected == .button(.mute) ? "Unassigned" : "—", Theme.tertiaryText)
        }
        var lines = checks.reversed().map {
            "\($0.page) · \($0.action)\n\($0.date.formatted(date: .abbreviated, time: .shortened))"
        }
        if let error = log.loadError { lines.append(error.localizedDescription) }
        detail.string = lines.joined(separator: "\n\n")
        detail.scrollToBeginningOfDocument(nil)
        details.isHidden = lines.isEmpty
        reveal.isEnabled = selectedFile != nil
        observe.isEnabled = info?.complete == true
    }

    // MARK: Faceplate

    @discardableResult
    private func add(_ control: HardwareControl, _ shape: HardwareKey.Shape, legend: String, name: String,
                     _ rect: NSRect) -> HardwareKey {
        let key = HardwareKey(shape, legend: legend, frame: rect)
        key.target = self
        key.action = #selector(selectControl(_:))
        key.toolTip = name
        key.identifier = NSUserInterfaceItemIdentifier(name)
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

        // Rear panel
        for (n, item) in [(9, "Phones"), (10, "Main Volume"), (8, "Mic Gain")].enumerated() {
            let x = FaceplateView.Layout.rearLegends[n].1
            add(.knob(item.0), .knob, legend: "", name: "Rear · \(item.1)",
                NSRect(x: x - 10, y: 8, width: 20, height: 20))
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
        for hid in 0..<16 {
            let printed = PadBank.printedIndex(hid) + 1
            add(.pad(hid), .pad, legend: "\(printed)", name: "Pad \(printed)",
                r(562 + CGFloat(hid % 4) * 84, 382 + CGFloat(hid / 4) * 84, 76, 76))
        }
    }
}
