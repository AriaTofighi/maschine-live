import Foundation
import PerformanceMIDI

/// Tempo-synced Note Repeat scheduler for held pads, modulated by live pad pressure.
final class NoteRepeater {
    enum Rate: Int, CaseIterable {
        case quarter, eighth, eighthTriplet, sixteenth, sixteenthTriplet, thirtySecond

        var label: String {
            switch self {
            case .quarter: return "1/4"
            case .eighth: return "1/8"
            case .eighthTriplet: return "1/8T"
            case .sixteenth: return "1/16"
            case .sixteenthTriplet: return "1/16T"
            case .thirtySecond: return "1/32"
            }
        }

        var beats: Double {
            switch self {
            case .quarter: return 1.0
            case .eighth: return 0.5
            case .eighthTriplet: return 1.0 / 3.0
            case .sixteenth: return 0.25
            case .sixteenthTriplet: return 1.0 / 6.0
            case .thirtySecond: return 0.125
            }
        }
    }

    private let queue = DispatchQueue(label: "mk3live.noterepeat", qos: .userInteractive)
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var active = false
    private var latched = false
    private var tempo: Double = 120.0
    private var rate: Rate = .sixteenth
    private var heldPads = [Int: (pitches: [UInt8], velocity: UInt8)]()
    private var soundingNotes = Set<UInt8>()
    private weak var port: PerformancePort?

    var isEnabled: Bool { lock.withLock { active || latched } }
    var isLatched: Bool { lock.withLock { latched } }
    var currentRate: Rate { lock.withLock { rate } }

    func setPort(_ value: PerformancePort?) { lock.withLock { port = value } }

    func setTempo(_ bpm: Double) {
        let clamped = max(20.0, min(999.0, bpm))
        let restart: Bool = lock.withLock {
            guard abs(tempo - clamped) > 0.01 else { return false }
            tempo = clamped
            return active || latched
        }
        if restart { reschedule() }
    }

    func setRate(_ next: Rate) {
        let restart: Bool = lock.withLock {
            guard rate != next else { return false }
            rate = next
            return active || latched
        }
        if restart { reschedule() }
    }

    func setHeld(_ down: Bool, shift: Bool) {
        let shouldStart: Bool
        let shouldStop: Bool
        (shouldStart, shouldStop) = lock.withLock {
            if down {
                if shift {
                    latched.toggle()
                    return (latched, !latched && !active)
                }
                if latched {
                    latched = false
                    active = false
                    return (false, true)
                }
                active = true
                return (true, false)
            } else {
                active = false
                return (false, !latched)
            }
        }
        if shouldStart { reschedule() }
        if shouldStop { stopAll() }
    }

    func updatePad(_ pad: Int, pitches: [UInt8], velocity: UInt8, down: Bool) {
        let fireImmediately: Bool = lock.withLock {
            if down && !pitches.isEmpty {
                let wasEmpty = heldPads[pad] == nil
                heldPads[pad] = (pitches, max(1, min(127, velocity)))
                return wasEmpty && (active || latched)
            } else {
                heldPads.removeValue(forKey: pad)
                return false
            }
        }
        if fireImmediately {
            queue.async { [weak self] in self?.pulse() }
        }
    }

    func stopAll() {
        let notesToRelease: [UInt8] = lock.withLock {
            active = false
            latched = false
            heldPads.removeAll()
            timer?.cancel()
            timer = nil
            let out = Array(soundingNotes)
            soundingNotes.removeAll()
            return out
        }
        for pitch in notesToRelease {
            try? port?.send([0x80, pitch, 0])
        }
    }

    private func reschedule() {
        queue.async { [weak self] in
            guard let self else { return }
            let interval = self.lock.withLock { 60.0 / self.tempo * self.rate.beats }
            self.lock.withLock {
                self.timer?.cancel()
                let t = DispatchSource.makeTimerSource(flags: .strict, queue: self.queue)
                t.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(1))
                t.setEventHandler { [weak self] in self?.pulse() }
                self.timer = t
                t.resume()
            }
        }
    }

    private func pulse() {
        let snapshot: ([Int: (pitches: [UInt8], velocity: UInt8)], Double, PerformancePort?) = lock.withLock {
            guard active || latched else { return ([:], 0.1, nil) }
            return (heldPads, 60.0 / tempo * rate.beats * 0.45, port)
        }
        guard let port = snapshot.2, !snapshot.0.isEmpty else { return }
        var fired = [UInt8]()
        for (_, item) in snapshot.0 {
            for pitch in item.pitches where pitch < 128 {
                try? port.send([0x90, pitch, item.velocity])
                fired.append(pitch)
            }
        }
        guard !fired.isEmpty else { return }
        lock.withLock { soundingNotes.formUnion(fired) }
        let gate = max(0.02, min(0.18, snapshot.1))
        queue.asyncAfter(deadline: .now() + gate) { [weak self] in
            guard let self else { return }
            let port = self.lock.withLock { () -> PerformancePort? in
                for p in fired { self.soundingNotes.remove(p) }
                return self.port
            }
            for pitch in fired { try? port?.send([0x80, pitch, 0]) }
        }
    }
}
