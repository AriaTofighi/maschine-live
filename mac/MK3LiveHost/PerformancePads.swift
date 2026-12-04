import Foundation
import PadKit
import PerformanceMIDI

/// Serializes strikes on the calling HID thread with timer expirations and desktop edits.
/// Callbacks made under this lock may enqueue UI work but must never wait for it.
final class PerformancePads {
    private let lock = NSLock()
    private let timers = DispatchQueue(label: "mk3live.peak", qos: .userInteractive)
    private var bank = PadBank()
    private var peaks = [Int: (pressure: Int, deadline: DispatchTime, timer: DispatchSourceTimer)]()
    private var deferredNotes: [UInt8]?
    private var velocity = VelocityMode.fixed
    private var shifted = false
    private var port: PerformancePort?
    var onEdge: ((Int, Bool) -> Void)?
    var onShortcut: ((PadEvent) -> Void)?
    var onSend: (([UInt8]) -> Void)?
    var onError: ((Error) -> Void)?

    var snapshot: PadBank { lock.withLock { bank } }
    var busy: Bool { lock.withLock { !peaks.isEmpty || !bank.held.isEmpty } }
    func setPort(_ value: PerformancePort?) { lock.withLock { port = value } }
    func setShift(_ value: Bool) { lock.withLock { shifted = value } }

    func setVelocity(_ value: VelocityMode) {
        lock.withLock {
            for pad in Array(peaks.keys) { finishPeak(pad) }
            velocity = value
        }
    }

    func bind(_ notes: [UInt8], deferWhileHeld: Bool) -> Bool {
        lock.withLock {
            if deferWhileHeld && (!bank.held.isEmpty || !peaks.isEmpty) {
                deferredNotes = notes
                return false
            }
            deferredNotes = nil
            bank.setNotes(notes)
            return true
        }
    }

    func sample(_ pad: Int, pressure: Int) {
        lock.withLock {
            let now = DispatchTime.now()
            if let peak = peaks[pad] {
                if now < peak.deadline && pressure > bank.release {
                    if pressure > peak.pressure { peaks[pad]?.pressure = pressure }
                    return
                }
                finishPeak(pad)
            }
            let shortcut = shifted && (pad == 12 || pad == 13)
            if velocity.windowMS > 0 && pressure >= bank.press && !bank.isDown(pad) && !shortcut {
                let timer = DispatchSource.makeTimerSource(flags: .strict, queue: timers)
                let deadline = now + .milliseconds(velocity.windowMS)
                timer.setEventHandler { [weak self] in
                    guard let self else { return }
                    self.lock.withLock {
                        if self.peaks[pad]?.deadline == deadline { self.finishPeak(pad) }
                    }
                }
                peaks[pad] = (pressure, deadline, timer)
                timer.schedule(deadline: deadline, leeway: .nanoseconds(0))
                timer.resume()
            } else {
                emit(pad, pressure: pressure, shift: shifted)
            }
        }
    }

    private func finishPeak(_ pad: Int) {
        guard let peak = peaks.removeValue(forKey: pad) else { return }
        peak.timer.cancel()
        emit(pad, pressure: peak.pressure, shift: false)
    }

    private func emit(_ pad: Int, pressure: Int, shift: Bool) {
        let before = bank.isSounding(pad)
        let strength = velocity.velocity(peak: pressure, threshold: bank.press)
        switch bank.input(pad, pressure: pressure, shift: shift, velocity: strength) {
        case .midi(let message): send(message)
        case let event?: onShortcut?(event)
        case nil: break
        }
        if before != bank.isSounding(pad) {
            if let notes = deferredNotes, peaks.isEmpty && bank.held.isEmpty {
                bank.setNotes(notes)
                deferredNotes = nil
            }
            onEdge?(pad, !before)
        }
    }

    private func send(_ message: [UInt8]) {
        do {
            guard let port else { return }
            try port.send(message)
            onSend?(message)
        } catch { onError?(error) }
    }

    func release(waitForRelease: Bool = false) {
        lock.withLock {
            if waitForRelease { bank.suppressUntilRelease(Array(peaks.keys)) }
            for peak in peaks.values { peak.timer.cancel() }
            peaks.removeAll()
            for message in bank.releaseAll(waitForRelease: waitForRelease) { send(message) }
            if let notes = deferredNotes { bank.setNotes(notes); deferredNotes = nil }
        }
    }
}
