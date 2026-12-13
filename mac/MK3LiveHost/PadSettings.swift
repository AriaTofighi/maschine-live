import AppKit
import PadKit

/// Only the user's playing preferences persist. The focused drum and calibration
/// belong to the current session and controller.
struct PadPreferences {
    private static let key = "padPreferences.v1"
    var response = PadResponse.default
    var mode = VelocityMode.defaultMode
    var dynamic = VelocityMode.defaultMode

    static func read(_ defaults: UserDefaults) -> Self {
        guard let values = defaults.dictionary(forKey: key) as? [String: Int] else { return Self() }
        var prefs = Self()
        if let mode = values["dynamic"].flatMap(VelocityMode.init(rawValue:)), mode != .fixed {
            prefs.dynamic = mode
        }
        prefs.mode = values["fixed"] == 1 ? .fixed : prefs.dynamic
        prefs.response.fixedVelocity = UInt8(min(127, max(1, values["strength"] ?? 100)))
        prefs.response.sensitivity = values["sensitivity"].flatMap(PadSensitivity.init(rawValue:)) ?? .defaultSensitivity
        prefs.response.curve = values["curve"].flatMap(VelocityCurve.init(rawValue:)) ?? .defaultCurve
        prefs.response.aftertouch = values["aftertouch"] != 0
        return prefs
    }

    func save(_ defaults: UserDefaults) {
        defaults.set(["dynamic": dynamic.rawValue, "fixed": mode == .fixed ? 1 : 0,
                      "strength": Int(response.fixedVelocity), "sensitivity": response.sensitivity.rawValue,
                      "curve": response.curve.rawValue, "aftertouch": response.aftertouch ? 1 : 0], forKey: Self.key)
    }
}

final class PadSettings: NSObject {
    private unowned let host: Host
    private let sensitivity = NSSlider(value: 50, minValue: 0, maxValue: 100, target: nil, action: nil)
    private let fixed = NSSlider(value: 100, minValue: 1, maxValue: 127, target: nil, action: nil)
    private let sensitivityValue = Text.label()
    private let fixedValue = Text.label()
    private let curve = NSPopUpButton()
    private let timing = NSPopUpButton()
    private let aftertouch = NSButton(checkboxWithTitle: "Polyphonic aftertouch", target: nil, action: nil)
    private(set) var window: NSWindow!

    init(host: Host) {
        self.host = host
        super.init()
        curve.addItems(withTitles: VelocityCurve.allCases.map(\.title))
        timing.addItems(withTitles: VelocityMode.allCases.map(\.title))
        for control: NSControl in [sensitivity, fixed, curve, timing, aftertouch] {
            control.target = self
            control.action = #selector(change(_:))
        }
        for slider in [sensitivity, fixed] {
            slider.widthAnchor.constraint(equalToConstant: 182).isActive = true
            slider.isContinuous = true
        }
        for value in [sensitivityValue, fixedValue] {
            value.widthAnchor.constraint(equalToConstant: 32).isActive = true
            value.alignment = .right
            value.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        }
        sensitivity.setAccessibilityLabel("Touch sensitivity")
        fixed.setAccessibilityLabel("Fixed velocity")
        curve.setAccessibilityLabel("Velocity scaling")
        timing.setAccessibilityLabel("Velocity mode")
        let reset = Controls.push("Reset Pad Settings", target: host, action: #selector(Host.resetPadSettings))
        let content = Controls.column([
            Controls.row("Touch sensitivity", [sensitivity, sensitivityValue]),
            Text.caption("Higher sensitivity picks up lighter taps."),
            Controls.row("Velocity scaling", [curve]),
            Controls.row("Velocity mode", [timing]),
            Controls.row("Fixed velocity", [fixed, fixedValue]),
            Controls.row(aftertouch, [reset])
        ], spacing: 14, insets: NSEdgeInsets(top: 16, left: 20, bottom: 20, right: 20))
        content.widthAnchor.constraint(equalToConstant: 432).isActive = true
        window = Host.makeWindow(title: "Pad Settings", content: content, utility: true)
        refresh()
    }

    func refresh() {
        let response = host.padResponse
        sensitivity.integerValue = response.sensitivity.rawValue
        sensitivityValue.stringValue = String(response.sensitivity.rawValue)
        fixed.integerValue = Int(response.fixedVelocity)
        fixedValue.stringValue = String(response.fixedVelocity)
        curve.selectItem(at: response.curve.rawValue)
        timing.selectItem(at: host.velocityMode.rawValue)
        aftertouch.state = response.aftertouch ? .on : .off
    }

    @objc private func change(_ sender: NSControl) {
        if sender === timing {
            host.selectVelocity(VelocityMode(rawValue: timing.indexOfSelectedItem) ?? .defaultMode)
            return
        }
        var next = host.padResponse
        next.sensitivity = PadSensitivity(rawValue: sensitivity.integerValue) ?? .defaultSensitivity
        next.fixedVelocity = UInt8(fixed.integerValue)
        next.curve = VelocityCurve(rawValue: curve.indexOfSelectedItem) ?? .defaultCurve
        next.aftertouch = aftertouch.state == .on
        host.setPadResponse(next)
    }
}

extension Host {
    func restorePadSettings(_ defaults: UserDefaults) {
        padDefaults = defaults
        padPreferences = PadPreferences.read(defaults)
        applyPadSettings()
    }

    @objc func showPadSettings() {
        NSApp.activate(ignoringOtherApps: true)
        if padSettings == nil { padSettings = PadSettings(host: self) }
        padSettings?.window.makeKeyAndOrderFront(nil)
    }

    @objc func resetPadSettings() {
        exitLevels()
        padPreferences = PadPreferences()
        applyPadSettings()
        updateLiveFaces()
    }

    private func applyPadSettings() {
        if velocityChoice.numberOfItems > 0 { velocityChoice.selectItem(at: velocityMode.rawValue) }
        performance.setResponse(padResponse)
        performance.setVelocity(velocityMode)
        inputTrace.record(.velocityMode, 0, captureVelocity, captureOnly: true)
        if let padDefaults { padPreferences.save(padDefaults) }
        padSettings?.refresh()
        updateLEDs()
    }

    func selectVelocity(_ mode: VelocityMode) {
        let wasLevels = levelNote != nil
        exitLevels()
        padPreferences.mode = mode
        if mode != .fixed { padPreferences.dynamic = mode }
        applyPadSettings()
        if wasLevels { updateLiveFaces() }
    }

    func adjustFixedVelocity(_ delta: Int) {
        padPreferences.response.fixedVelocity = UInt8(min(127, max(1, Int(padResponse.fixedVelocity) + delta)))
        selectVelocity(.fixed)
        showToast("Fixed velocity · \(padResponse.fixedVelocity)")
    }

    @objc func changeVelocity() {
        selectVelocity(VelocityMode(rawValue: velocityChoice.indexOfSelectedItem) ?? .defaultMode)
    }

    @objc func chooseVelocityMode(_ item: NSMenuItem) {
        if let mode = VelocityMode(rawValue: item.tag) { selectVelocity(mode) }
    }

    @objc func chooseVelocityCurve(_ item: NSMenuItem) {
        guard let curve = VelocityCurve(rawValue: item.tag) else { return }
        padPreferences.response.curve = curve
        applyPadSettings()
    }

    @objc func toggleAftertouch() {
        padPreferences.response.aftertouch.toggle()
        applyPadSettings()
    }

    func setPadResponse(_ next: PadResponse) {
        padPreferences.response = next
        applyPadSettings()
    }
}
