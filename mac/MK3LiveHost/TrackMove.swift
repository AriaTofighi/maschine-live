import AppKit
import ApplicationServices
import PanelKit
import ControlLink

/// One outstanding request. The Remote Script checks the selection and verifies
/// the resulting permutation. Never retry an ambiguous keyboard edit.
final class TrackMove {
    private var pending: String?
    private var requestedAt: TimeInterval = 0
    private let queue = DispatchQueue(label: "mk3live.track-move", qos: .userInitiated)

    func request(_ host: Host, page: ControlPage, delta: Int) {
        guard pending == nil else { return }
        guard let data = page.arrange, let row = data.tracks.firstIndex(where: \.selected),
              let session = host.session, host.arranger else {
            host.showToast("Select a track in Live’s Arrangement")
            return
        }
        guard AXIsProcessTrusted() else {
            host.showToast("Allow MK3Live in Privacy & Security → Accessibility", seconds: 5)
            return
        }
        let token = UUID().uuidString
        pending = token
        requestedAt = ProcessInfo.processInfo.systemUptime
        host.bridge?.command("track.move_prepare", session: session, fields: [
            "generation": page.generation, "index": data.trackOffset + row, "delta": delta, "token": token
        ])
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self, weak host] in
            guard let self, self.pending == token else { return }
            self.pending = nil
            host?.showToast("Move timed out · check Live")
        }
    }

    func receive(_ host: Host, _ result: CommandResult) {
        guard let token = result.fields["token"] as? String, pending == token else { return }
        if result.action == "track.move_verify" || !result.ok {
            pending = nil
            host.showToast(result.message ?? "Move unavailable · check Live")
            return
        }
        guard result.action == "track.move_prepare",
              let session = result.fields["session"] as? String, host.session == session,
              let index = result.fields["index"] as? Int, let delta = result.fields["delta"] as? Int,
              let generation = result.fields["generation"] as? Int,
              host.controls.page?.generation == generation, host.arranger, !host.livePlaying,
              let app = NSWorkspace.shared.frontmostApplication, app.bundleIdentifier == "com.ableton.live" else {
            pending = nil
            host.showToast(result.message ?? "Bring Live’s Arrangement to the front")
            return
        }
        let pid = app.processIdentifier
        let deadline = min(requestedAt + 0.7, ProcessInfo.processInfo.systemUptime + 0.35)
        queue.async { [weak self, weak host] in
            let sent = Self.move(pid: pid, index: index, delta: delta, deadline: deadline)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                guard let self, let host, self.pending == token else { return }
                guard sent, host.session == session else {
                    self.pending = nil
                    host.showToast("Focus the selected track header in Live")
                    return
                }
                host.bridge?.command("track.move_verify", session: session, fields: ["token": token])
            }
        }
    }

    private static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value
    }

    private static func move(pid: pid_t, index: Int, delta: Int, deadline: TimeInterval) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        func focused() -> AXUIElement? {
            guard let value = attribute(app, kAXFocusedUIElementAttribute),
                  CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }
        func press(_ key: CGKeyCode, command: Bool) -> Bool {
            guard ProcessInfo.processInfo.systemUptime < deadline,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid,
                  let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else { return false }
            down.flags = command ? [.maskCommand, .maskNumericPad, .maskSecondaryFn] : []
            up.flags = down.flags
            down.postToPid(pid)
            up.postToPid(pid)
            return true
        }
        guard let initial = focused() else { return false }
        if let value = attribute(initial, kAXValueAttribute) as? String, value.hasPrefix("Timeline,"),
           let parent = attribute(initial, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID(),
           attribute(parent as! AXUIElement, kAXIdentifierAttribute) as? String == "ArrangementView" {
            guard press(53, command: false) else { return false } // Escape to the track header
            Thread.sleep(forTimeInterval: 0.06)
        }
        guard let header = focused(),
              attribute(header, kAXRoleAttribute) as? String == kAXRowRole,
              attribute(header, kAXIdentifierAttribute) as? String == "ArrangementView.Track[\(index)].TitleBar"
        else { return false }
        return press(delta < 0 ? 126 : 125, command: true)
    }
}
