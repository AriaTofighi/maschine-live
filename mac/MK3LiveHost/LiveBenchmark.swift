import AppKit
import ControlLink

/// Opt-in, sequential trial. Only the generated silent fixture can accept probe commands.
/// Keep the raw clocks separate. The reporting tool handles cross-clock estimates.
final class LiveBenchmark {
    private unowned let host: Host
    private let output: URL
    let hardware: Bool
    private let listenerOnly: Bool
    private let count: Int
    private let windowMode: String
    private var rows = [[String: UInt64]]()
    private var trial = [String: UInt64]()
    private var sequence = 0
    private var expected = ""
    private var session = ""
    private var finished = false
    private let launch = DispatchTime.now().uptimeNanoseconds
    var activeInput: UInt64? { trial["state"] == nil ? nil : trial["input"] }
    private var now: UInt64 { DispatchTime.now().uptimeNanoseconds }

    init?(host: Host, arguments: [String] = CommandLine.arguments) {
        guard let index = arguments.firstIndex(of: "--measure-live"), arguments.count == index + 5,
              let count = Int(arguments[index + 2]), (2...100000).contains(count),
              ["visible", "minimized", "hidden"].contains(arguments[index + 3]) else { return nil }
        hardware = arguments[index + 4].hasPrefix("hardware")
        listenerOnly = arguments[index + 4].hasSuffix("-listener")
        self.host = host
        self.output = URL(fileURLWithPath: arguments[index + 1])
        self.count = count
        self.windowMode = arguments[index + 3]
        DispatchQueue.main.async { [weak self] in self?.start() }
    }

    private func start() {
        let ready = host.controls.clockOffset != nil && Self.accepts(host.tracks)
        guard let id = host.session, ready, !hardware || (host.panelReady && host.mk3Connected) else {
            guard now - launch < 15_000_000_000 else {
                return finish(ready ? "Check MK3 displays and HID." : "Check MK3 Probe.als and the Live connection.")
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.start() }
            return
        }
        session = id
        switch windowMode {
        case "hidden": NSApp.hide(nil)
        case "minimized": host.window.miniaturize(nil)
        default: NSApp.activate(ignoringOtherApps: true); host.window.makeKeyAndOrderFront(nil)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.next() }
    }

    static func accepts(_ tracks: [TrackStrip]) -> Bool {
        tracks.map(\.name) == (0..<8).map { "MK3 Probe \($0)" } && !tracks.contains(where: \.arm)
    }

    private func next() {
        guard host.session == session, Self.accepts(host.tracks),
              let selected = host.tracks.firstIndex(where: \.selected), selected < 2 else {
            return finish("Session or track selection changed.")
        }
        if sequence > 0 {
            guard trial["state"] != nil, trial["finishNs"] != nil else {
                return finish("Missing command result or selection feedback at trial \(sequence).")
            }
            if sequence > 10 { rows.append(trial) }
            if rows.count == count { return finish() }
        }
        sequence += 1
        let target = 1 - selected
        expected = host.tracks[target].name
        trial = ["input": now, "preview": host.previewVisible ? 1 : 0,
                 "panels": host.panelReady ? 1 : 0, "hid": host.mk3Connected ? 1 : 0]
        host.input.deliverControl { [weak self] in
            guard let self, !self.finished else { return }
            self.host.bridge?.command("track.select", session: self.session,
                                       fields: ["index": target, "benchmark": self.sequence, "listenerOnly": self.listenerOnly])
        }
        // One request at a time. Allow a slow callback to finish, without
        // attributing a late write to the next trial.
        // A repeatable permutation of 50...70 ms avoids sampling a single timer phase.
        let delay = 50 + (sequence * 13) % 21
        trial["delayMs"] = UInt64(delay)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) { [weak self] in self?.settle() }
    }

    private func settle() {
        if now - trial["input", default: 0] < 3_000_000_000 &&
            (trial["state"] == nil || host.renderPending || host.ledPending) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.005) { [weak self] in self?.settle() }
        } else {
            host.panels.afterPendingTransfers { [weak self] in self?.next() }
        }
    }

    func result(_ trace: LiveBridge.Message) {
        guard trace["benchmark"] as? Int == sequence, trace["ok"] as? Bool == true else { return }
        for key in ["sentNs", "arrivedNs", "applyNs", "finishNs", "returnedNs"] {
            trial[key] = trace[key] as? UInt64
        }
    }

    func published(_ timestamp: UInt64, listener: UInt64?, state: LiveState) {
        guard !expected.isEmpty, state.selected == expected, trial["state"] == nil else { return }
        if let listener, let began = trial["applyNs"], listener >= began, listener <= timestamp {
            trial["selectionNs"] = listener
        }
        trial["published"] = timestamp
        trial["state"] = now
    }

    func record(_ stage: String, at time: UInt64, input: UInt64?) {
        guard let input, input == activeInput, let state = trial["state"], time >= state, trial[stage] == nil else { return }
        trial[stage] = time
    }

    private func finish(_ error: String? = nil) {
        finished = true
        var report: [String: Any] = ["rows": rows, "requested": count, "window": windowMode, "listenerOnly": listenerOnly,
                                     "cadence": "50-70ms", "hardware": hardware, "playing": host.livePlaying]
        report["error"] = error
        do {
            let staging = output.appendingPathExtension("partial")
            try JSONSerialization.data(withJSONObject: report).write(to: staging, options: .withoutOverwriting)
            try FileManager.default.moveItem(at: staging, to: output)
        } catch { host.showToast(error.localizedDescription) }
        if windowMode == "hidden" { NSApp.unhide(nil) }
        if host.window.isMiniaturized { host.window.deminiaturize(nil) }
        host.liveBenchmark = nil
        if !hardware { host.startHardwareMonitoring() }
    }
}
