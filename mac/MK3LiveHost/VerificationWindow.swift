import AppKit
import PadKit
import MK3Kit

private final class PanelDiagram: NSView {
    override var isFlipped: Bool { true }
}

final class VerificationWindow: NSObject {
    private unowned let host: Host
    let window: NSWindow
    private let board = PanelDiagram(frame: NSRect(x: 0, y: 0, width: 728, height: 510))
    private let layerChoice = NSSegmentedControl(labels: ["Hardware input", "MIDI output", "Live confirmed"],
                                                trackingMode: .selectOne, target: nil, action: nil)
    private let summary = Text.caption()
    private let name = Text.label("", size: 19, weight: .semibold)
    private let instruction = Text.caption()
    private let latestResult = Text.caption()
    private let details = NSTextView.scrollableTextView()
    private var detail: NSTextView { details.documentView as! NSTextView }
    private let capture = NSButton()
    private let permission = NSButton()
    private let observe = NSButton()
    private let reveal = NSButton()
    private var buttons = [HardwareControl: NSButton]()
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
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1008, height: 635),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Hardware Verification"
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .darkAqua)
        window.center()
        window.setFrameAutosaveName("MK3HardwareVerification")
        layerChoice.selectedSegment = 0
        layerChoice.target = self
        layerChoice.action = #selector(changeLayer)
        capture.target = self
        capture.action = #selector(toggleCapture)
        capture.bezelStyle = .rounded
        permission.title = "Open Input Monitoring…"
        permission.target = self
        permission.action = #selector(openInputSettings)
        permission.bezelStyle = .rounded
        permission.isHidden = true
        observe.title = "Log an observation in Live…"
        observe.target = self
        observe.action = #selector(logObservation)
        observe.bezelStyle = .rounded
        instruction.identifier = NSUserInterfaceItemIdentifier("gestureInstructions")
        instruction.preferredMaxLayoutWidth = 200
        instruction.textColor = Theme.primaryText
        latestResult.identifier = NSUserInterfaceItemIdentifier("captureResult")
        latestResult.preferredMaxLayoutWidth = 200
        detail.isEditable = false
        detail.drawsBackground = false
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = Theme.primaryText
        detail.textContainerInset = NSSize(width: 0, height: 4)
        details.hasVerticalScroller = true
        details.drawsBackground = false
        details.heightAnchor.constraint(equalToConstant: 208).isActive = true
        reveal.title = "Show capture in Finder"
        reveal.target = self
        reveal.action = #selector(revealCapture)
        reveal.bezelStyle = .rounded
        let inspector = Card("Selected control", rows: [name, instruction, latestResult, details, reveal, observe])
        inspector.widthAnchor.constraint(equalToConstant: 236).isActive = true
        buildBoard()
        board.widthAnchor.constraint(equalToConstant: 728).isActive = true
        board.heightAnchor.constraint(equalToConstant: 510).isActive = true
        let body = Controls.hstack([board, inspector], spacing: 12)
        body.alignment = .top
        let header = Controls.hstack([layerChoice, capture, permission], spacing: 20)
        let layout = Controls.column([header, summary, body], spacing: 12,
                                     insets: NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16))
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        layout.layoutSubtreeIfNeeded()
        layout.frame = NSRect(origin: .zero, size: layout.fittingSize)
        scroll.documentView = layout
        window.contentView = scroll
        window.contentMinSize = NSSize(width: 680, height: 450)

    }

    func show() {
        refresh()
        readCaptures()
        window.makeKeyAndOrderFront(nil)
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

    func showError(_ error: Error) { summary.stringValue = error.localizedDescription }

    func updateCaptureGuidance() {
        let active = host.inputTrace.isActive
        let control = names[selected] ?? selected.key
        capture.title = active ? "Stop Capture" : "Start Capture"
        capture.isEnabled = active || (host.inputStarted && host.mk3Connected)
        permission.isHidden = host.inputStarted || host.inputNotice.stringValue.isEmpty
        let gesture = selected.gesture(named: control)
        if !host.inputStarted {
            instruction.stringValue = (host.inputNotice.stringValue.isEmpty
                ? "Connect your MK3 or turn on MK3 input in the main window." : host.inputNotice.stringValue) + "\n" + gesture
        } else if !host.mk3Connected {
            instruction.stringValue = "Waiting for the MK3. Check its USB connection and power.\n" + gesture
        } else {
            instruction.stringValue = (active ? "Recording. " : "Click Start Capture. ") + gesture + " Then click Stop Capture."
        }
        if let latest {
            if latest[selected]?.complete == true {
                latestResult.stringValue = "Last saved capture ✓ Complete gesture for " + control + "."
            } else if latest[selected]?.seen == true {
                latestResult.stringValue = "Last saved capture recorded part of the gesture for " + control + "."
            } else if latest.values.contains(where: { $0.seen }) {
                latestResult.stringValue = "Last saved capture received other input. No gesture for " + control + "."
            } else {
                latestResult.stringValue = "Last saved capture received no hardware input."
            }
        } else { latestResult.stringValue = "Awaiting the first saved capture." }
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
        alert.informativeText = "\(names[control] ?? control.key) · \(page). Describe what you saw or heard."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 330, height: 24))
        field.placeholderString = "e.g. Recorded MIDI note 36 on the Drums track"
        alert.accessoryView = field
        alert.addButton(withTitle: "Save observation")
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
        var count = 0
        for (key, button) in buttons {
            let info = proof.controls[key]
            let complete = [info?.complete == true, info?.note != nil, verified.contains(key.key)][layer]
            let partial = layer == 0 && info?.seen == true && !complete
            let mark = complete ? "✓ " : partial ? "◐ " : ""
            if complete { count += 1 }
            let color = complete ? NSColor.systemMint : partial ? .systemYellow : NSColor(white: 0.82, alpha: 1)
            let title = mark + (button.identifier?.rawValue ?? "")
            button.attributedTitle = NSAttributedString(string: title, attributes: [.font: button.font!, .foregroundColor: color])
            button.layer?.borderWidth = key == selected ? 2 : 0.7
            button.layer?.borderColor = (key == selected ? NSColor.systemOrange : Theme.stroke).cgColor
            button.setAccessibilityLabel("\(names[key] ?? key.key), \(complete ? "verified" : partial ? "partial" : "untested")")
        }
        let criteria = ["complete input gestures", "pads with matching MIDI note pairs", "controls confirmed in Live"][layer]
        summary.stringValue = "\(count) \(criteria)  ·  \(captureCount) saved captures  ·  ✓ Verified   ◐ Partial   Unmarked = no evidence" + readStatus
        let info = proof.controls[selected]
        name.stringValue = names[selected] ?? selected.key
        var lines = ["HARDWARE INPUT", info?.complete == true ? "✓ Complete gesture captured." :
                        info?.seen == true ? "◐ Partial gesture captured." : "Awaiting a capture."]
        reveal.isEnabled = selectedFile != nil
        if case .pad = selected {
            lines += ["", "HOST MIDI OUTPUT"]
            if let note = info?.note {
                lines.append(info?.attributed == true ? "✓ Sent note \(note) on and off from this pad." :
                    "✓ Note \(note) on and off matched both pad edges in an older capture (default note map).")
            } else { lines.append("Awaiting a matching note pair.") }
        }
        lines += ["", "ABLETON LIVE"]
        let checks = log.checks.filter { $0.control == selected.key }
        if checks.isEmpty {
            lines.append(selected == .button(.mute) ? "The physical Mute button currently has no Live action assigned." :
                "Awaiting a successful Live command reply or your observation in Live.")
        }
        for check in checks.reversed() {
            lines += ["\(check.observed ? "Observed" : "Acknowledged") · \(check.page)",
                      check.action, check.date.formatted(date: .abbreviated, time: .shortened)]
        }
        if let error = log.loadError { lines.append(error.localizedDescription) }
        detail.string = lines.joined(separator: "\n")
        detail.scrollToBeginningOfDocument(nil)
        observe.isEnabled = info?.complete == true
    }

    private func add(_ control: HardwareControl, _ label: String, _ rect: NSRect, name: String? = nil, radius: CGFloat = 5) {
        let button = NSButton(frame: rect)
        button.isBordered = false
        button.title = label
        button.font = .systemFont(ofSize: rect.height < 23 ? 9 : 11, weight: .medium)
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor(white: 0.15, alpha: 1).cgColor
        button.layer?.cornerRadius = radius
        button.target = self
        button.action = #selector(selectControl(_:))
        button.toolTip = name ?? label
        button.identifier = NSUserInterfaceItemIdentifier(label)
        buttons[control] = button
        names[control] = name ?? label
        board.addSubview(button)
    }

    private func buildBoard() {
        board.wantsLayer = true
        board.layer?.backgroundColor = NSColor(white: 0.09, alpha: 1).cgColor
        board.layer?.cornerRadius = 14
        func row(_ items: [(MK3Button, String)], _ x: Int, _ y: Int, _ w: Int, _ h: Int = 23) {
            for (n, item) in items.enumerated() {
                add(.button(item.0), item.1, NSRect(x: x + n*(w+4), y: y, width: w, height: h))
            }
        }
        func label(_ title: String, _ rect: NSRect, screen: Bool = false) {
            let field = Text.label(title, size: screen ? 13 : 10, weight: .medium, color: screen ? .systemTeal : Theme.secondaryText)
            field.frame = rect
            if screen {
                field.alignment = .center
                field.drawsBackground = true
                field.backgroundColor = NSColor(white: 0.055, alpha: 1)
            }
            board.addSubview(field)
        }
        // Positions follow NI's Maschine Hardware Layout, viewed from the player.
        let left: [[(MK3Button, String)]] = [
            [(.channelMidi,"Channel"),(.plugin,"Plug-in")],[(.arranger,"Arranger"),(.mixer,"Mixer")],
            [(.browser,"Browser"),(.sampling,"Sampling")],[(.arrowLeft,"Page ◀"),(.arrowRight,"Page ▶")],
            [(.fileSave,"File"),(.settings,"Settings")],[(.auto,"Auto"),(.macroSet,"Macro")]]
        for (r, items) in left.enumerated() { row(items, 12, 12+r*25, 69, 22) }
        for i in 0..<8 {
            let x = 198+i*64
            let button = MK3Button.allCases.first { $0.displayButtonIndex == i }!
            let touch = MK3Button.allCases.first { $0.knobTouchIndex == i }!
            add(.button(button), "\(i+1)", NSRect(x: x, y: 12, width: 58, height: 23), name: "Screen button \(i+1)")
            add(.knob(i), "\(i+1)", NSRect(x: x+4, y: 106, width: 48, height: 36), name: "Knob \(i+1) · turn", radius: 15)
            add(.button(touch), "Touch", NSRect(x: x, y: 145, width: 58, height: 18), name: "Knob \(i+1) · touch")
        }
        label("", NSRect(x: 198, y: 42, width: 249, height: 56), screen: true)
        label("", NSRect(x: 455, y: 42, width: 249, height: 56), screen: true)
        label("4D ENCODER", NSRect(x: 14, y: 179, width: 115, height: 15))
        row([(.navUp,"▲")], 49, 197, 42, 19)
        add(.button(.navLeft), "◀", NSRect(x: 12, y: 219, width: 30, height: 23), name: "4D encoder · left")
        add(.button(.navPush), "Push", NSRect(x: 44, y: 219, width: 50, height: 23), name: "4D encoder · push")
        add(.button(.navRight), "▶", NSRect(x: 96, y: 219, width: 31, height: 23), name: "4D encoder · right")
        row([(.navDown,"▼")], 49, 245, 42, 19)
        add(.encoder, "Turn", NSRect(x: 12, y: 269, width: 55, height: 22), name: "4D encoder · turn")
        add(.button(.navTouch), "Touch", NSRect(x: 71, y: 269, width: 56, height: 22), name: "4D encoder · touch")
        for (r, item) in [(MK3Button.volume,"Volume"),(.swing,"Swing"),(.tempo,"Tempo")].enumerated() {
            row([item], 135, 194+r*31, 52, 27)
        }
        row([(.noteRepeat,"Note repeat")], 191, 194, 84, 39)
        row([(.lock,"Lock")], 191, 238, 84, 39)
        row([(.pitch,"Pitch"),(.mod,"Mod"),(.performFX,"Perform"),(.notes,"Notes")], 12, 299, 63)
        add(.strip, "Touch strip", NSRect(x: 12, y: 327, width: 264, height: 26))
        for i in 0..<8 {
            let group = MK3Button.allCases.first { $0.groupIndex == i }!
            let letter = Array("ABCDEFGH")[i]
            add(.button(group), String(letter), NSRect(x: 12+(i%4)*67, y: 363+(i/4)*25, width: 63, height: 22), name: "Group \(letter)")
        }
        row([(.restart,"Restart"),(.erase,"Erase"),(.tap,"Tap"),(.follow,"Follow")], 12, 425, 63)
        row([(.play,"Play"),(.rec,"Rec"),(.stop,"Stop"),(.shift,"Shift")], 12, 453, 63)
        row([(.fixedVel,"Fixed vel"),(.padMode,"Pad mode"),(.keyboard,"Keyboard"),(.chords,"Chords"),(.step,"Step")], 289, 179, 81, 26)
        let modes: [(MK3Button,String)] = [(.scene,"Scene"),(.pattern,"Pattern"),(.events,"Events"),(.variation,"Variation"),
                                          (.duplicate,"Duplicate"),(.select,"Select"),(.solo,"Solo"),(.mute,"Mute")]
        for (i,item) in modes.enumerated() { row([item], 289, 213+i*33, 81, 29) }
        for hid in 0..<16 {
            let printed = PadBank.printedIndex(hid)+1
            add(.pad(hid), "\(printed)", NSRect(x: 374+(hid%4)*85, y: 213+(hid/4)*66, width: 81, height: 62), name: "Pad \(printed)")
        }
        label("REAR · FACING JACKS", NSRect(x: 14, y: 487, width: 130, height: 16))
        for (n, item) in [(9,"Phones"),(10,"Main volume"),(8,"Mic gain")].enumerated() {
            add(.knob(item.0), item.1, NSRect(x: 148+n*108, y: 484, width: 102, height: 21), name: "Rear · \(item.1)")
        }
    }
}
