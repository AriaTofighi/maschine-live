import AppKit
import MK3Kit
import PadKit

extension NSToolbarItem.Identifier {
    static let transport = NSToolbarItem.Identifier("transport")
    static let pages = NSToolbarItem.Identifier("pages")
    static let status = NSToolbarItem.Identifier("status")
    static let check = NSToolbarItem.Identifier("check")
    static let size = NSToolbarItem.Identifier("size")
}

extension Host: NSToolbarDelegate, NSMenuItemValidation {
    var hostVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "development"
    }

    static func makeWindow(title: String, content: NSView, utility: Bool = false) -> NSWindow {
        let backdrop = Backdrop()
        content.translatesAutoresizingMaskIntoConstraints = false
        backdrop.addSubview(content)
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = title
        window.titlebarAppearsTransparent = true
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = backdrop
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: backdrop.safeAreaLayoutGuide.topAnchor),
            content.leadingAnchor.constraint(equalTo: backdrop.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: backdrop.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: backdrop.bottomAnchor)
        ])
        if utility { window.styleMask.remove(.miniaturizable) }
        window.isReleasedWhenClosed = false
        backdrop.layoutSubtreeIfNeeded()
        window.setContentSize(backdrop.fittingSize)
        window.center()
        return window
    }

    func buildInterface() {
        NSApp.appearance = NSAppearance(named: .darkAqua)
        NSApp.mainMenu = mainMenu()
        controls.prepare()

        velocityChoice.addItems(withTitles: VelocityMode.allCases.map(\.title))
        velocityChoice.selectItem(at: velocityMode.rawValue)
        velocityChoice.target = self
        velocityChoice.action = #selector(changeVelocity)
        velocityChoice.toolTip = "Pad velocity"
        panelMode.selectedSegment = 2
        frameRate.selectedSegment = 2
        panicButton.hasDestructiveAction = true
        panicButton.toolTip = "Release every held note (⌘.)"
        hitButton.toolTip = "Play the bottom-left pad"
        inputSwitch.target = self
        inputSwitch.action = #selector(inputSwitched)
        displaySwitch.target = self
        displaySwitch.action = #selector(displaySwitched)
        for toggle in [inputSwitch, displaySwitch] { toggle.controlSize = .mini }
        for notice in [inputNotice, displayNotice] {
            notice.isHidden = true
            notice.maximumNumberOfLines = 2
            notice.textColor = Theme.primaryText
        }

        // The on-screen MK3 is the window.
        let stage = device.view
        stage.translatesAutoresizingMaskIntoConstraints = false

        // A notice bar appears only when something needs attention.
        let warning = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill",
                                                 accessibilityDescription: "Attention")!)
        warning.contentTintColor = .systemYellow
        let settings = Controls.push("Open Settings", target: self, action: #selector(openInputMonitoring), size: .small)
        let messages = NSStackView(views: [inputNotice, displayNotice])
        messages.orientation = .vertical
        messages.alignment = .leading
        messages.spacing = 2
        let notices = Controls.hstack([warning, messages, NSView(), settings], spacing: 8)
        notices.edgeInsets = NSEdgeInsets(top: 8, left: 16, bottom: 8, right: 16)
        notices.isHidden = true
        noticeBar = notices
        self.settingsButton = settings

        // One control bar, grouped by hairlines, in the spirit of Live's own status bar.
        let speaker = NSImageView(image: NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "Volume")!)
        speaker.contentTintColor = Theme.secondaryText
        volumeValue.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        volumeValue.alignment = .right
        volumeValue.widthAnchor.constraint(greaterThanOrEqualToConstant: 44).isActive = true
        let volume = Controls.hstack([speaker, volumeValue, liveButtons[2], liveButtons[3]], spacing: 4)
        let pads = Controls.hstack([velocityChoice, previousBank, nextBank, reference, makePlayableButton], spacing: 4)
        liveStatus.font = .systemFont(ofSize: 11)
        liveStatus.alignment = .center
        liveStatus.isHidden = true
        let hardware = Controls.hstack([mk3Pill, inputSwitch, displayPill, displaySwitch], spacing: 6)
        hardware.setCustomSpacing(14, after: inputSwitch)
        let bar = Controls.hstack([volume, Controls.divider(), pads, NSView(), liveStatus, NSView(),
                                   hardware, Controls.divider(), panicButton], spacing: 12)
        bar.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 12)
        bar.heightAnchor.constraint(equalToConstant: 38).isActive = true
        for case let spacer in bar.arrangedSubviews where type(of: spacer) == NSView.self {
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        }
        for control in [velocityChoice, panicButton, reference, makePlayableButton] { control.controlSize = .small }
        for case let button as NSButton in [liveButtons[2], liveButtons[3], previousBank, nextBank] as [NSView] {
            button.controlSize = .small
            button.bezelStyle = .accessoryBarAction
            button.isBordered = true
        }
        velocityChoice.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        panicButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        reference.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        makePlayableButton.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        let column = NSStackView(views: [stage, notices, Hairline(), bar])
        column.orientation = .vertical
        column.spacing = 0
        for view in column.arrangedSubviews {
            view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        }

        window = Host.makeWindow(title: "Maschine Live", content: column)
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.styleMask.insert(.resizable)
        let toolbar = NSToolbar(identifier: "main")
        toolbar.delegate = self
        toolbar.displayMode = .iconOnly
        toolbar.allowsUserCustomization = false
        toolbar.centeredItemIdentifiers = [.pages]
        window.toolbar = toolbar
        window.toolbarStyle = .unified
        showVersions(script: nil)
        updateDesktopControls()
        updateIndicators()
        collapsed = UserDefaults.standard.bool(forKey: Self.collapsedKey)
        sizeWindow(animate: false)
        window.center()
        updateModeControls()
        if NSApp.isActive { window.makeKeyAndOrderFront(nil) } else { window.orderBack(nil) }
    }

    @objc func openInputMonitoring() { NSWorkspace.shared.open(MK3InputMonitoringAccess.settingsURL) }

    // MARK: Size and mode

    static let collapsedKey = "collapsedToDisplays"
    private static let barHeight: CGFloat = 39

    var collapsed: Bool {
        get { device.stage.collapsed }
        set { device.stage.collapsed = newValue }
    }

    /// Sizes the window to the faceplate, or to the screens close-up, keeping its top edge in place.
    func sizeWindow(animate: Bool) {
        guard let window else { return }
        let screen = (window.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let chrome = window.frame.height - window.contentLayoutRect.height
        let notices = noticeBar.map { $0.isHidden ? 0 : $0.fittingSize.height } ?? 0
        let below = Self.barHeight + notices
        let inspector = device.checking ? DeviceSurface.inspectorWidth + 1 : 0
        let design = FaceplateView.design
        var size: NSSize
        let minimum: NSSize
        if collapsed {
            let region = FaceplateStage.screenRegion
            let width = min(900, screen.width - inspector - 40)
            size = NSSize(width: width, height: width * region.height / region.width + below)
            minimum = NSSize(width: 520 + inspector, height: 300 + chrome)
        } else {
            let plateHeight = min(design.height * 0.92, screen.height - chrome - below - 24)
            let plateWidth = plateHeight * design.width / design.height
            size = NSSize(width: plateWidth, height: plateHeight + below)
            minimum = NSSize(width: 640 + inspector, height: 520 + chrome)
        }
        size.width += inspector
        var frame = window.frame
        let top = frame.maxY
        frame.size = NSSize(width: size.width, height: size.height + chrome)
        frame.origin.y = top - frame.height
        frame.origin.x = min(max(frame.origin.x, screen.minX), screen.maxX - frame.width)
        frame.origin.y = max(frame.origin.y, screen.minY)

        let target = Morph.State(frame: frame, reveal: collapsed ? 0 : 1, inspector: device.checking ? 1 : 0)
        let current = Morph.State(frame: window.frame, reveal: device.stage.reveal, inspector: device.inspectorReveal)
        let morph = device.morph ?? Morph(window: window) { [weak self, weak window] state in
            guard let self, let window else { return }
            self.device.inspectorReveal = state.inspector
            self.device.stage.reveal = state.reveal
            window.setFrame(state.frame, display: true)
        }
        device.morph = morph
        // Let the window pass through sizes between the two layouts while it moves.
        window.contentMinSize = NSSize(width: min(minimum.width, window.contentMinSize.width),
                                       height: min(minimum.height, window.contentMinSize.height))
        let settle: () -> Void = { [weak window] in window?.contentMinSize = minimum }
        if animate && window.isVisible {
            morph.run(from: current, to: target, finished: settle)
        } else {
            morph.jump(to: target, finished: settle)
        }
    }

    @objc func toggleCollapsed() {
        if !collapsed && device.checking { device.checking = false }
        collapsed.toggle()
        UserDefaults.standard.set(collapsed, forKey: Self.collapsedKey)
        updateModeControls()
        sizeWindow(animate: true)
    }

    @objc func toggleChecking() {
        if collapsed {
            collapsed = false
            UserDefaults.standard.set(false, forKey: Self.collapsedKey)
        }
        device.checking.toggle()
        if device.checking { device.releaseLatches() }
        updateModeControls()
        sizeWindow(animate: true)
    }

    /// Swaps playing tools for checking tools in the toolbar.
    func updateModeControls() {
        let checking = device.checking
        for view in [liveButtons[0], liveButtons[1], sessionRecord, controls.chooser] as [NSView] { view.isHidden = checking }
        device.capture.isHidden = !checking
        device.layerChoice.isHidden = !checking
        checkButton.state = checking ? .on : .off
        checkButton.image = NSImage(systemSymbolName: checking ? "checkmark.seal.fill" : "checkmark.seal",
                                    accessibilityDescription: "Check Controls")
        checkButton.contentTintColor = checking ? .controlAccentColor : nil
        sizeButton.image = NSImage(systemSymbolName: collapsed ? "arrow.up.left.and.arrow.down.right" : "arrow.down.right.and.arrow.up.left",
                                   accessibilityDescription: collapsed ? "Show Controller" : "Show Displays Only")
        sizeButton.toolTip = collapsed ? "Show the whole controller (⌘\\)" : "Show only the displays (⌘\\)"
        device.updateCaptureGuidance()
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.transport, .flexibleSpace, .pages, .flexibleSpace, .status, .check, .size]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case .transport:
            let buttons = [liveButtons[0], liveButtons[1], sessionRecord]
            for button in buttons {
                button.bezelStyle = .toolbar
                button.controlSize = .large
                button.widthAnchor.constraint(equalToConstant: 34).isActive = true
            }
            item.label = "Transport"
            item.view = Controls.hstack(buttons + [device.capture], spacing: 2)
        case .pages:
            item.label = "Page"
            item.view = Controls.hstack([controls.chooser, device.layerChoice], spacing: 0)
        case .status:
            item.label = "Status"
            item.view = livePill
        case .check:
            item.label = "Check Controls"
            item.view = checkButton
        case .size:
            item.label = "Size"
            item.view = sizeButton
        default: return nil
        }
        return item
    }

    // MARK: State

    /// Shows or hides a view; the faceplate gives up or takes back the room.
    func setVisible(_ view: NSView, _ visible: Bool) {
        guard view.isHidden == visible else { return }
        view.isHidden = !visible
    }

    func showVersions(script: String?) {
        let base = "Host \(hostVersion)"
        versionFooter.stringValue = script.map { base + " · Script " + $0 } ?? base
        linkVersion.stringValue = base + (script.map { " · Script \($0) · Protocol 1" } ?? " · Remote Script not connected") +
            (timing.isEmpty || script == nil ? "" : "\nLive timer " + timing + " ms")
    }

    func updateIndicators() {
        if session != nil {
            livePill.state = .active
            livePill.toolTip = "Connected to Live"
        } else if let bridgeError {
            livePill.state = .fault
            livePill.toolTip = bridgeError
        } else {
            livePill.state = .idle
            livePill.toolTip = "Waiting for the Remote Script"
        }
        mk3Pill.state = !inputStarted ? .idle : mk3Connected ? .active : .pending
        mk3Pill.toolTip = inputStarted ? (mk3Connected ? "Connected" : "Waiting for the MK3") : "Input off"
        inputState.stringValue = inputStarted && !mk3Connected ? "Searching…" : ""
        inputSwitch.state = inputStarted ? .on : .off
        setVisible(inputNotice, !inputNotice.stringValue.isEmpty)

        var problem: String?
        if case .busy = panels.status {
            switch panels.lastError {
            case MK3DisplayError.exclusivelyOwned(let owner)?: problem = "In use by \(owner)"
            case MK3DisplayError.interfaceNotFound?: problem = "Connect the MK3 to use its displays."
            case let error?: problem = error.localizedDescription
            case nil: problem = "Displays unavailable"
            }
        }
        displayPill.state = panelReady ? .active : !displaysWanted ? .idle : problem == nil ? .pending : .fault
        displayPill.toolTip = panelReady ? "Showing Live" : displaysWanted ? (problem ?? "Claiming…") : "Released"
        displaySwitch.state = displaysWanted ? .on : .off
        displayState.stringValue = displaysWanted && !panelReady && problem == nil ? "Claiming…" : ""
        inputSwitch.toolTip = mk3Pill.toolTip
        displaySwitch.toolTip = displayPill.toolTip
        displayNotice.stringValue = displaysWanted ? problem ?? "" : ""
        setVisible(displayNotice, !displayNotice.stringValue.isEmpty)
        settingsButton?.isHidden = inputNotice.stringValue.isEmpty || inputStarted
        if let noticeBar { setVisible(noticeBar, !inputNotice.isHidden || !displayNotice.isHidden) }
        device.updateCaptureGuidance()
    }

    @objc func inputSwitched() {
        if (inputSwitch.state == .on) != inputStarted { toggleInput() }
        updateIndicators()
    }

    @objc func displaySwitched() {
        if displaySwitch.state == .on { claim() } else { releasePanels() }
    }

    @objc func toggleDisplays() {
        if displaysWanted { releasePanels() } else { claim() }
    }

    @objc func toggleAutoArmOnSelect() {
        controls.autoArmOnSelect.toggle()
    }

    @objc func openPigmentsBrowser() {
        guard session != nil else { return }
        if controls.page?.mode != "Browser" { controls.select("Browser") }
        controls.pigmentsBrowserActive = true
    }

    @objc func exportPigmentsLibrary() {
        let devScript = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("scripts/export-pigments-racks.py")
        let fallbackScript: URL? = FileManager.default.fileExists(atPath: devScript.path) ? devScript : nil
        guard let script = Bundle.main.url(forResource: "export-pigments-racks", withExtension: "py") ?? fallbackScript,
              let template = pigmentsTemplateURL else {
            let alert = NSAlert()
            alert.messageText = "Pigments exporter unavailable"
            alert.informativeText = "Make sure Arturia Pigments and the MK3PigmentsTemplate.adg template are installed."
            alert.runModal()
            return
        }
        let library = abletonUserLibraryURL
        let alert = NSAlert()
        alert.messageText = "Export Pigments Racks to Ableton User Library?"
        alert.informativeText = "This generates pre-mapped .adg racks (with each preset's custom macro names and 8 knob banks) in \(library.path)/Presets/Instruments/MK3Live Pigments/."
        alert.addButton(withTitle: "Export All")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        liveStatus.stringValue = "Exporting Pigments racks…"
        setVisible(liveStatus, true)
        DispatchQueue.global(qos: .userInitiated).async {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            proc.arguments = [script.path, "--force", "--template", template.path, "--library", library.path]
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = outPipe
            do {
                try proc.run()
                proc.waitUntilExit()
                let msg = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Done"
                DispatchQueue.main.async {
                    self.liveStatus.stringValue = msg.isEmpty ? "Pigments export complete" : msg
                    self.setVisible(self.liveStatus, true)
                }
            } catch {
                DispatchQueue.main.async {
                    self.liveStatus.stringValue = "Export failed: \(error.localizedDescription)"
                    self.setVisible(self.liveStatus, true)
                }
            }
        }
    }

    @objc func choosePage(_ item: NSMenuItem) {
        controls.select(controls.modes[item.tag])
    }

    // MARK: Diagnostics

    @objc func showVerification() {
        if !device.checking { toggleChecking() }
        window.makeKeyAndOrderFront(nil)
    }

    @objc func showBench() {
        if let benchWindow { benchWindow.makeKeyAndOrderFront(nil); return }
        panelMode.controlSize = .regular
        frameRate.controlSize = .regular
        let regionToggle = NSButton(checkboxWithTitle: "Use region writes", target: self, action: #selector(toggleRegionWrites(_:)))
        regionToggle.state = panels.isRegionWritesEnabled ? .on : .off
        let display = Card("Display test", rows: [
            Controls.row("Panels", [panelMode]),
            Controls.row("Frame rate", [frameRate]),
            regionToggle,
            Controls.hstack([Controls.push("Send Frame", target: self, action: #selector(drawTest)),
                             Controls.push("Measure 5 s", target: self, action: #selector(startBenchmark))]),
            rate
        ])
        let capture = Card("Input capture", rows: [
            Controls.hstack([captureButton, Controls.push("Export TSV…", target: self, action: #selector(exportTrace))]),
            events, captureSaveStatus,
            Controls.push("Check Controls", target: self, action: #selector(showVerification))
        ])
        let report = Card("Report", rows: [
            linkVersion, route,
            Controls.push("Export Diagnostics…", target: self, action: #selector(exportDiagnostics))
        ])
        let column = Controls.column([display, capture, report], spacing: 12,
                                     insets: NSEdgeInsets(top: 8, left: 16, bottom: 16, right: 16))
        column.widthAnchor.constraint(equalToConstant: 392).isActive = true
        let bench = Host.makeWindow(title: "Diagnostics", content: column, utility: true)
        bench.makeKeyAndOrderFront(nil)
        benchWindow = bench
        inputTrace.setObserveLatest(true)
    }

    // MARK: Menus

    func mainMenu() -> NSMenu {
        func item(_ title: String, _ action: Selector?, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command,
                  target: AnyObject? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = modifiers
            item.target = target
            return item
        }
        func menu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let top = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            top.submenu = menu
            return top
        }
        let pageKeys = Array("1234567890")
        let pages = controls.modes.enumerated().map { index, mode -> NSMenuItem in
            let key = pageKeys.indices.contains(index) ? String(pageKeys[index]) : ""
            let page = item(mode, #selector(choosePage(_:)), key, target: self)
            page.tag = index
            return page
        }
        let windowMenu = menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            .separator(),
            item("Diagnostics", #selector(showBench), "d", [.command, .option], target: self)
        ])
        let viewMenu = menu("View", [
            item("Show Displays Only", #selector(toggleCollapsed), "\\", target: self),
            item("Check Controls", #selector(toggleChecking), "k", target: self)
        ])
        NSApp.windowsMenu = windowMenu.submenu
        var helpItems = [item("Maschine Live Guide", #selector(showGuide), "?", target: self)]
        if fullGuideURL != nil { helpItems.append(item("Full Guide", #selector(openFullGuide), target: self)) }
        let helpMenu = menu("Help", helpItems)
        NSApp.helpMenu = helpMenu.submenu
        let velocityItems = VelocityMode.allCases.map { mode -> NSMenuItem in
            let entry = item(mode.title, #selector(chooseVelocityMode(_:)), target: self)
            entry.tag = mode.rawValue
            return entry
        }
        let curveItems = VelocityCurve.allCases.map { curve -> NSMenuItem in
            let entry = item(curve.title, #selector(chooseVelocityCurve(_:)), target: self)
            entry.tag = curve.rawValue
            return entry
        }
        let sensitivityItems = PadSensitivity.allCases.map { level -> NSMenuItem in
            let entry = item(level.title, #selector(choosePadSensitivity(_:)), target: self)
            entry.tag = level.rawValue
            return entry
        }
        let padsMenu = menu("Pads", [
            menu("Velocity", velocityItems),
            menu("Curve", curveItems),
            menu("Sensitivity", sensitivityItems),
            .separator(),
            item("Polyphonic Aftertouch", #selector(toggleAftertouch), target: self)
        ])
        let root = NSMenu()
        [
            menu("Maschine Live", [
                item("About Maschine Live", #selector(NSApplication.orderFrontStandardAboutPanel(_:))),
                .separator(),
                item("Hide Maschine Live", #selector(NSApplication.hide(_:)), "h"),
                item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]),
                item("Show All", #selector(NSApplication.unhideAllApplications(_:))),
                .separator(),
                item("Quit Maschine Live", #selector(NSApplication.terminate(_:)), "q")
            ]),
            menu("File", [
                item("Export Diagnostics…", #selector(exportDiagnostics), "e", [.command, .shift], target: self),
                item("Export Input Capture…", #selector(exportTrace), target: self),
                .separator(),
                item("Close", #selector(NSWindow.performClose(_:)), "w")
            ]),
            menu("Controller", [
                item("MK3 Input", #selector(toggleInput), "i", target: self),
                item("Claim Displays", #selector(toggleDisplays), "d", [.command, .shift], target: self),
                .separator()
            ] + pages + [
                .separator(),
                item("Auto-Arm on Track Select (A–H)", #selector(toggleAutoArmOnSelect), target: self),
                item("Browse Pigments Presets", #selector(openPigmentsBrowser), "p", [.command, .shift], target: self),
                item("Export Pigments Racks to Live Library…", #selector(exportPigmentsLibrary), target: self),
                .separator(),
                item("Test Pad", #selector(hitPad), "t", target: self),
                item("Panic", #selector(panicNotes), ".", target: self),
                .separator(),
                item("Reload Shortcuts", #selector(PageControls.reloadMappings), "r", [.command, .shift], target: controls),
                item("Restore Default Shortcuts", #selector(PageControls.restoreMappings), target: controls)
            ]),
            padsMenu,
            viewMenu,
            windowMenu,
            helpMenu
        ].forEach(root.addItem)
        return root
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleInput): item.state = inputStarted ? .on : .off
        case #selector(toggleDisplays): item.state = displaysWanted ? .on : .off
        case #selector(hitPad): return hitButton.isEnabled
        case #selector(toggleCollapsed): item.title = collapsed ? "Show Controller" : "Show Displays Only"
        case #selector(toggleChecking): item.state = device.checking ? .on : .off
        case #selector(choosePage(_:)):
            item.state = controls.chooser.selectedSegment == item.tag ? .on : .off
            return session != nil
        case #selector(chooseVelocityMode(_:)):
            item.state = velocityMode.rawValue == item.tag ? .on : .off
        case #selector(chooseVelocityCurve(_:)):
            item.state = padResponse.curve.rawValue == item.tag ? .on : .off
        case #selector(choosePadSensitivity(_:)):
            item.state = padResponse.sensitivity.rawValue == item.tag ? .on : .off
        case #selector(toggleAftertouch):
            item.state = padResponse.aftertouch ? .on : .off
        case #selector(toggleAutoArmOnSelect):
            item.state = controls.autoArmOnSelect ? .on : .off
        case #selector(openPigmentsBrowser):
            return session != nil && pigments.isAvailable
        default: break
        }
        return true
    }
}
