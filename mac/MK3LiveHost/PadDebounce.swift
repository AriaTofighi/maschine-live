import Foundation
import PadKit

/// Each input path owns a gate. Performance callbacks take the HID lock, page callbacks stay on the main queue.
final class PadDebounce {
    private struct Release {
        let start: UInt64
        let timer: DispatchSourceTimer
    }
    private let queue: DispatchQueue
    private let lock: NSLock?
    private var pending = [Int: Release]()
    var trigger = PadTriggerGate()

    init(queue: DispatchQueue = .main, lock: NSLock? = nil) {
        self.queue = queue
        self.lock = lock
    }

    deinit { cancelAll() }

    static func isNoteOff(flags: Int, hardware: Bool) -> Bool {
        hardware && (flags == 0x2 || flags == 0x3)
    }

    func accepts(_ pad: Int, pressure: Int, press: Int, release: Int, flags: Int, hardware: Bool, now: UInt64) -> Bool {
        guard hardware else { return pressure >= press }
        return trigger.observeIdle(pad, pressure: pressure, pressLimit: press, releaseLimit: release,
                                   hardwareNoteOn: flags == 0x1 && pressure >= press, nowNS: now)
    }

    func cancel(_ pad: Int) { pending.removeValue(forKey: pad)?.timer.cancel() }

    func cancelAll() {
        for release in pending.values { release.timer.cancel() }
        pending.removeAll()
    }

    /// Return true when the caller should release immediately. Otherwise wait for another sample or the timer.
    func shouldRelease(_ pad: Int, hardware: Bool, noteOff: Bool, now: UInt64, expired: @escaping () -> Void) -> Bool {
        let delay = trigger.releaseDebounceNS
        guard hardware, !noteOff, delay > 0 else { return true }
        if let release = pending[pad] {
            return now >= release.start && now - release.start >= delay
        }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
        let identity = ObjectIdentifier(timer as AnyObject)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock?.lock()
            defer { self.lock?.unlock() }
            guard let active = self.pending[pad], ObjectIdentifier(active.timer as AnyObject) == identity else { return }
            self.cancel(pad)
            expired()
        }
        pending[pad] = Release(start: now, timer: timer)
        timer.schedule(deadline: .now() + .nanoseconds(Int(delay)), leeway: .nanoseconds(0))
        timer.resume()
        return false
    }

    func commit(_ pad: Int, wasDown: Bool, peak: Int, pressure: Int, release: Int,
                hardware: Bool, blockTail: Bool, now: UInt64) {
        cancel(pad)
        guard hardware else { return }
        if wasDown {
            trigger.recordRelease(pad, peak: peak, pressure: pressure, releaseLimit: release, nowNS: now, blockTail: blockTail)
        } else if blockTail {
            trigger.blockUntilRelease(pad, pressure: pressure, releaseLimit: release)
        }
    }
}
