import AppKit
import MK3Kit

extension NSToolbarItem.Identifier {
    static let pages = NSToolbarItem.Identifier("pages")
    static let status = NSToolbarItem.Identifier("status")
    static let controller = NSToolbarItem.Identifier("controller")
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
        window.isMovableByWindowBackground = true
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
        controls.chooser.controlSize = .large

        velocityChoice.addItems(withTitles: ["Fixed velocity", "First contact", "Peak · 2 ms", "Peak · 4 ms"])
        velocityChoice.target = self
        velocityChoice.action = #selector(changeVelocity)
        panelMode.selectedSegment = 2
        frameRate.selectedSegment = 2
        panicButton.hasDestructiveAction = true
        panicButton.toolTip = "Release every held note"
        hitButton.toolTip = "Play the bottom-left pad"
        inputSwitch.target = self
        inputSwitch.action = #selector(inputSwitched)
        displaySwitch.target = self
        displaySwitch.action = #selector(displaySwitched)
        for notice in [inputNotice, displayNotice] { notice.isHidden = true; notice.preferredMaxLayoutWidth = 240 }

        let stage = Surface(fill: Theme.stage, radius: 14)
        let screens = Controls.hstack(previews, spacing: 16)
        screens.translatesAutoresizingMaskIntoConstraints = false
        stage.addSubview(screens)
        NSLayoutConstraint.activate([
            screens.topAnchor.constraint(equalTo: stage.topAnchor, constant: 18),
            screens.bottomAnchor.constraint(equalTo: stage.bottomAnchor, constant: -18),
            screens.leadingAnchor.constraint(equalTo: stage.leadingAnchor, constant: 18),
            screens.trailingAnchor.constraint(equalTo: stage.trailingAnchor, constant: -18)
        ])
        liveStatus.alignment = .center
        liveStatus.isHidden = true

        let transportRow = Controls.hstack([liveButtons[0], liveButtons[1], sessionRecord])
        transportRow.distribution = .fillEqually
        let transport = Card("Transport", rows: [
            transportRow,
            Controls.row("Volume", [volumeValue, liveButtons[2], liveButtons[3]])
        ])
        let actions = Controls.hstack([hitButton, panicButton])
        actions.distribution = .fillEqually
        let pads = Card("Pads", rows: [
            Controls.row("Velocity", [velocityChoice]),
            Controls.row("Bank", [previousBank, nextBank]),
            reference,
            actions
        ])
        let hardware = Card("Hardware", rows: [
            Controls.row(mk3Pill, [inputState, inputSwitch]),
            inputNotice,
            Controls.row(displayPill, [displayState, displaySwitch]),
            displayNotice
        ])
        let cards = Controls.hstack([transport, pads, hardware], spacing: 14)
        cards.alignment = .top
        cards.distribution = .fillEqually
        for card in cards.arrangedSubviews { card.bottomAnchor.constraint(equalTo: cards.bottomAnchor).isActive = true }

        let diagnostics = NSButton(title: "Diagnostics", target: self, action: #selector(showBench))
        diagnostics.isBordered = false
        diagnostics.image = NSImage(systemSymbolName: "waveform.path.ecg", accessibilityDescription: "Diagnostics")
        diagnostics.imagePosition = .imageOnly
        diagnostics.contentTintColor = Theme.tertiaryText
        diagnostics.toolTip = "Diagnostics"
        let footer = Controls.row(route, [versionFooter, diagnostics])

        let column = Controls.column([stage, liveStatus, cards, footer], spacing: 16,
                                     insets: NSEdgeInsets(top: 6, left: 24, bottom: 14, right: 24))
        column.setCustomSpacing(10, after: stage)
        column.setCustomSpacing(18, after: cards)

        window = Host.makeWindow(title: "Maschine Live", content: column)
        window.titleVisibility = .hidden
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
        fitWindow()
        window.center()
        if NSApp.isActive { window.makeKeyAndOrderFront(nil) } else { window.orderBack(nil) }
    }

    // MARK: Toolbar

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .pages, .flexibleSpace, .status, .space, .controller]
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        toolbarDefaultItemIdentifiers(toolbar)
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        let item = NSToolbarItem(itemIdentifier: id)
        switch id {
        case .pages:
            item.label = "Page"
            item.view = controls.chooser
        case .status:
            item.label = "Status"
            item.view = livePill
        case .controller:
            item.label = "Controller"
            item.toolTip = "On-Screen Controller"
            item.image = NSImage(systemSymbolName: "slider.horizontal.3", accessibilityDescription: "On-Screen Controller")
            item.isBordered = true
            item.target = controls
            item.action = #selector(PageControls.showControls)
        default: return nil
        }
        return item
    }

    // MARK: State

    /// Shows or hides a view and resizes the window to its content when that changes.
    func setVisible(_ view: NSView, _ visible: Bool) {
        guard view.isHidden == visible else { return }
        view.isHidden = !visible
        DispatchQueue.main.async { [weak self] in self?.fitWindow() }
    }

    func fitWindow() {
        guard let window, let content = window.contentView, let column = content.subviews.first else { return }
        content.layoutSubtreeIfNeeded()
        let height = column.fittingSize.height + content.safeAreaInsets.top
        guard abs(content.frame.height - height) > 0.5 else { return }
        var frame = window.frame
        frame.origin.y += frame.height - height
        frame.size.height = height
        window.setFrame(frame, display: true, animate: window.isVisible)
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
            case MK3DisplayError.interfaceNotFound?: problem = "Connect the MK3 to claim its displays"
            case let error?: problem = error.localizedDescription
            case nil: problem = "Displays unavailable"
            }
        }
        displayPill.state = panelReady ? .active : !displaysWanted ? .idle : problem == nil ? .pending : .fault
        displayPill.toolTip = panelReady ? "Showing Live" : displaysWanted ? (problem ?? "Claiming…") : "Released"
        displaySwitch.state = displaysWanted ? .on : .off
        displayState.stringValue = displaysWanted && !panelReady && problem == nil ? "Claiming…" : ""
        displayNotice.stringValue = displaysWanted ? problem ?? "" : ""
        setVisible(displayNotice, !displayNotice.stringValue.isEmpty)
        verificationWindow?.updateCaptureGuidance()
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

    @objc func choosePage(_ item: NSMenuItem) {
        controls.select(controls.modes[item.tag])
    }

    // MARK: Diagnostics

    @objc func showVerification() {
        if verificationWindow == nil { verificationWindow = VerificationWindow(host: self) }
        verificationWindow?.show()
    }

    @objc func showBench() {
        if let benchWindow { benchWindow.makeKeyAndOrderFront(nil); return }
        panelMode.controlSize = .regular
        frameRate.controlSize = .regular
        let display = Card("Display Test", rows: [
            Controls.row("Panels", [panelMode]),
            Controls.row("Frame rate", [frameRate]),
            NSButton(checkboxWithTitle: "Use region writes", target: self, action: #selector(toggleRegionWrites(_:))),
            Controls.hstack([Controls.push("Send Frame", target: self, action: #selector(drawTest)),
                             Controls.push("Measure 5 s", target: self, action: #selector(startBenchmark))]),
            rate
        ])
        let capture = Card("Input Capture", rows: [
            Controls.hstack([captureButton, Controls.push("Export TSV…", target: self, action: #selector(exportTrace))]),
            events, captureSaveStatus,
            Controls.push("Hardware Verification…", target: self, action: #selector(showVerification))
        ])
        let report = Card("Report", rows: [
            linkVersion,
            Controls.push("Export Diagnostics…", target: self, action: #selector(exportDiagnostics))
        ])
        let column = Controls.column([display, capture, report], spacing: 12,
                                     insets: NSEdgeInsets(top: 8, left: 16, bottom: 16, right: 16))
        column.widthAnchor.constraint(equalToConstant: 392).isActive = true
        let bench = Host.makeWindow(title: "Diagnostics", content: column, utility: true)
        bench.makeKeyAndOrderFront(nil)
        benchWindow = bench
    }

    // MARK: Menus

    private func mainMenu() -> NSMenu {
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
        let pages = controls.modes.enumerated().map { index, mode -> NSMenuItem in
            let page = item(mode, #selector(choosePage(_:)), String(index + 1), target: self)
            page.tag = index
            return page
        }
        let windowMenu = menu("Window", [
            item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"),
            .separator(),
            item("On-Screen Controller", #selector(PageControls.showControls), "k", target: controls),
            item("Hardware Verification", #selector(showVerification), target: self),
            item("Diagnostics", #selector(showBench), "d", [.command, .option], target: self)
        ])
        NSApp.windowsMenu = windowMenu.submenu
        var helpItems = [item("Maschine Live Guide", #selector(showGuide), "?", target: self)]
        if fullGuideURL != nil { helpItems.append(item("Full Guide", #selector(openFullGuide), target: self)) }
        let helpMenu = menu("Help", helpItems)
        NSApp.helpMenu = helpMenu.submenu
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
                item("Panic", #selector(panicNotes), ".", target: self)
            ]),
            windowMenu,
            helpMenu
        ].forEach(root.addItem)
        return root
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleInput): item.state = inputStarted ? .on : .off
        case #selector(toggleDisplays): item.state = displaysWanted ? .on : .off
        case #selector(choosePage(_:)):
            item.state = controls.chooser.selectedSegment == item.tag ? .on : .off
            return session != nil
        default: break
        }
        return true
    }
}
