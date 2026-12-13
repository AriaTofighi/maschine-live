import Foundation
import PanelKit
import PerformanceMIDI

/// Tempo-synced Note Repeat for held pads.
///
/// Drum pads repeat together. In arp mode (Keys and Chords) the held notes play one at a time,
/// Up, Down or Up & down. While Live is playing, pulses land on Live's beat grid; when it is
/// stopped they run freely from the first hit.
final class NoteRepeater {
    enum ArpStyle: Int, CaseIterable {
        case up, down, upDown
        var label: String { NoteRepeatStatus.arpStyles[rawValue] }
    }

    private let queue = DispatchQueue(label: "mk3live.noterepeat", qos: .userInteractive)
    private let lock = NSLock()
    private var timer: DispatchSourceTimer?
    private var active = false
    private var latched = false
    private var tempo: Double = 120.0
    private var division = 2          // 1/16
    private var triplet = false
    private var arpMode = false
    private var arpStyle = ArpStyle.up
    private var arpStep = 0
    private var lastArpPitch: UInt8?
    /// Live's beat at a host uptime, for grid alignment.
    private var clock: (hostNs: Double, beat: Double, running: Bool)?
    private var heldPads = [Int: (pitches: [UInt8], velocity: UInt8)]()
    private var soundingNotes = [UInt8: Int]()
    private var pulseToken = 0
    /// Where pulses go: the performance MIDI port, or a capture in tests.
    private var output: (([UInt8]) -> Void)?

    var isEnabled: Bool { lock.withLock { active || latched } }
    var isLatched: Bool { lock.withLock { latched } }
    var isArp: Bool { lock.withLock { arpMode } }

    var status: NoteRepeatStatus? {
        lock.withLock {
            guard active || latched else { return nil }
            return NoteRepeatStatus(division: division, triplet: triplet, latched: latched,
                                    arp: arpMode ? arpStyle.label : nil)
        }
    }

    /// Beats between pulses.
    static func beats(division: Int, triplet: Bool) -> Double {
        let straight = [1.0, 0.5, 0.25, 0.125][max(0, min(3, division))]
        return triplet ? straight * 2 / 3 : straight
    }

    func setPort(_ value: PerformancePort?) {
        setOutput(value.map { port in { [weak port] bytes in try? port?.send(bytes) } })
    }

    func setOutput(_ sink: (([UInt8]) -> Void)?) { lock.withLock { output = sink } }

    func resetSession() {
        stopAll()
        lock.withLock {
            clock = nil
            tempo = 120
            arpMode = false
            arpStep = 0
            lastArpPitch = nil
        }
    }

    func setTempo(_ bpm: Double) {
        let clamped = max(20.0, min(999.0, bpm))
        lock.withLock { tempo = clamped }
    }

    /// `hostNs` is Live's sample time converted to this process's uptime clock.
    func setClock(hostNs: Double?, beat: Double, tempo bpm: Double, running: Bool) {
        lock.withLock {
            clock = hostNs.map { ($0, beat, running) }
            tempo = max(20.0, min(999.0, bpm))
        }
    }

    func setDivision(_ next: Int) { lock.withLock { division = max(0, min(3, next)) } }
    func toggleTriplet() { lock.withLock { triplet.toggle() } }
    func setArpStyle(_ style: ArpStyle) { lock.withLock { arpStyle = style; realignArp() } }

    /// Keys and Chords arpeggiate; Drum repeats held pads together.
    func setArpMode(_ on: Bool) {
        lock.withLock {
            guard arpMode != on else { return }
            arpMode = on
            arpStep = 0
        }
    }

    func toggleLatch() {
        let (start, stop): (Bool, Bool) = lock.withLock {
            latched.toggle()
            return (latched && !active, !latched && !active)
        }
        if start { scheduleNext() }
        if stop { stopAll() }
    }

    func setHeld(_ down: Bool, shift: Bool) {
        let (start, stop): (Bool, Bool) = lock.withLock {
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
            }
            active = false
            return (false, !latched)
        }
        if start {
            // Already holding notes: start the pattern from the top right away.
            let holding = lock.withLock { () -> Bool in
                arpStep = 0
                lastArpPitch = nil
                return !heldPads.isEmpty
            }
            if holding { queue.async { [weak self] in self?.restart() } } else { scheduleNext() }
        }
        if stop { stopAll() }
    }

    func updatePad(_ pad: Int, pitches: [UInt8], velocity: UInt8, down: Bool) {
        let fireNow: Bool = lock.withLock {
            if down && !pitches.isEmpty {
                let first = heldPads.isEmpty
                heldPads[pad] = (pitches, max(1, min(127, velocity)))
                if first {
                    arpStep = 0
                    lastArpPitch = nil
                } else {
                    realignArp()
                }
                return first && (active || latched)
            }
            heldPads.removeValue(forKey: pad)
            realignArp()
            return false
        }
        // A fresh press restarts the pattern from the top and restarts the pulse clock from the hit.
        if fireNow { queue.async { [weak self] in self?.restart() } }
    }

    /// Keeps the arp moving from the note it just played when held notes are added or released,
    /// instead of jumping by index (which repeats or skips notes).
    private func realignArp() {
        guard arpMode, let last = lastArpPitch else { return }
        let order = Self.arpOrder(heldPitches().map(\.key), style: arpStyle)
        guard !order.isEmpty else { return }
        if let i = order.firstIndex(of: last) {
            arpStep = (i + 1) % order.count
        } else {
            // The last note was released: continue with the next note above (or below for Down) it.
            let after = order.firstIndex { arpStyle == .down ? $0 < last : $0 > last }
            arpStep = (after ?? 0) % order.count
        }
    }

    private func heldPitches() -> [UInt8: UInt8] {
        var velocity = [UInt8: UInt8]()
        for item in heldPads.values { for p in item.pitches where p < 128 { velocity[p] = max(velocity[p] ?? 0, item.velocity) } }
        return velocity
    }

    /// Seconds from a fresh hit to the second pulse. Free-running, that is one full step. On Live's grid the
    /// hit stands in for the nearest grid line, so the first note lasts 0.5–1.5 steps instead of a sliver.
    static func delayAfterHit(beat: Double?, step: Double, tempo: Double) -> Double {
        let spb = 60.0 / tempo
        guard let beat else { return step * spb }
        let claimed = (beat / step).rounded() * step
        return (claimed + step - beat) * spb
    }

    /// Plays the first pulse now and restarts the timer from it.
    private func restart() {
        // `gate` overrides the pulse's default gate only in arp mode; drum hits keep the short drum gate.
        let (fire, gate): (Bool, Double?) = lock.withLock {
            timer?.cancel()
            timer = nil
            guard active || latched else { return (false, nil) }
            let step = Self.beats(division: division, triplet: triplet)
            let nowNs = Double(DispatchTime.now().uptimeNanoseconds)
            let beat = clock.flatMap { $0.running ? $0.beat + (nowNs - $0.hostNs) / 1e9 * tempo / 60.0 : nil }
            let delay = Self.delayAfterHit(beat: beat, step: step, tempo: tempo)
            let t = DispatchSource.makeTimerSource(flags: .strict, queue: queue)
            t.schedule(deadline: .now() + delay, leeway: .microseconds(500))
            t.setEventHandler { [weak self] in self?.pulse(reschedule: true) }
            timer = t
            t.resume()
            return (true, arpMode ? delay * 0.8 : nil)
        }
        guard fire else { return }
        pulse(reschedule: false, gate: gate)
    }

    func stopAll() {
        let release: [UInt8] = lock.withLock {
            active = false
            latched = false
            heldPads.removeAll()
            timer?.cancel()
            timer = nil
            let out = Array(soundingNotes.keys)
            soundingNotes.removeAll()
            return out
        }
        let output = lock.withLock { self.output }
        for pitch in release { output?([0x80, pitch, 0]) }
    }

    // MARK: - Scheduling

    private func interval() -> Double { 60.0 / tempo * Self.beats(division: division, triplet: triplet) }

    /// One arp cycle. Up & down turns at the ends without repeating them.
    static func arpOrder(_ pitches: [UInt8], style: ArpStyle) -> [UInt8] {
        let ascending = Array(Set(pitches)).sorted()
        switch style {
        case .up: return ascending
        case .down: return ascending.reversed()
        case .upDown: return ascending.count > 2 ? ascending + ascending.dropFirst().dropLast().reversed() : ascending
        }
    }

    /// Seconds from `beat` to the next grid line `step` beats apart, skipping one closer than 4 ms.
    static func secondsToGrid(beat: Double, step: Double, tempo: Double) -> Double {
        let spb = 60.0 / tempo
        var next = (beat / step).rounded(.up) * step
        if (next - beat) * spb < 0.004 { next += step }
        return (next - beat) * spb
    }

    /// Seconds until the next pulse: the next grid line while Live plays, otherwise one interval.
    private func delayToNext(nowNs: Double) -> Double {
        let step = Self.beats(division: division, triplet: triplet)
        guard let clock, clock.running else { return step * 60.0 / tempo }
        let beatNow = clock.beat + (nowNs - clock.hostNs) / 1e9 * tempo / 60.0
        return Self.secondsToGrid(beat: beatNow, step: step, tempo: tempo)
    }

    private func scheduleNext() {
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                self.timer?.cancel()
                guard self.active || self.latched else { self.timer = nil; return }
                let delay = self.delayToNext(nowNs: Double(DispatchTime.now().uptimeNanoseconds))
                let t = DispatchSource.makeTimerSource(flags: .strict, queue: self.queue)
                t.schedule(deadline: .now() + delay, leeway: .microseconds(500))
                t.setEventHandler { [weak self] in self?.pulse(reschedule: true) }
                self.timer = t
                t.resume()
            }
        }
    }

    private func nextArpNote() -> (UInt8, UInt8)? {
        let velocity = heldPitches()
        let order = Self.arpOrder(Array(velocity.keys), style: arpStyle)
        guard !order.isEmpty else { return nil }
        let pitch = order[arpStep % order.count]
        arpStep = (arpStep + 1) % max(1, order.count)
        lastArpPitch = pitch
        return (pitch, velocity[pitch] ?? 100)
    }

    private func pulse(reschedule: Bool, gate override: Double? = nil) {
        let snapshot: (notes: [(UInt8, UInt8)], gate: Double, output: (([UInt8]) -> Void)?)? = lock.withLock {
            guard active || latched else { return nil }
            let gate = override ?? (arpMode ? interval() * 0.8 : max(0.02, min(0.18, interval() * 0.45)))
            if heldPads.isEmpty { return ([], gate, output) }
            if arpMode {
                return (nextArpNote().map { [$0] } ?? [], gate, output)
            }
            return (heldPitches().map { ($0.key, $0.value) }, gate, output)
        }
        guard let snapshot else { return }
        if reschedule { scheduleNext() }
        guard let send = snapshot.output, !snapshot.notes.isEmpty else { return }
        let fired = snapshot.notes.map(\.0)
        // A pitch still sounding from the last pulse is released first so it retriggers cleanly.
        let (retrigger, token): ([UInt8], Int) = lock.withLock {
            pulseToken &+= 1
            let retrigger = fired.filter { soundingNotes[$0] != nil }
            for pitch in fired { soundingNotes[pitch] = pulseToken }
            return (retrigger, pulseToken)
        }
        for pitch in retrigger { send([0x80, pitch, 0]) }
        for (pitch, velocity) in snapshot.notes { send([0x90, pitch, velocity]) }
        queue.asyncAfter(deadline: .now() + max(0.02, snapshot.gate)) { [weak self] in
            guard let self else { return }
            let (send, release): ((([UInt8]) -> Void)?, [UInt8]) = self.lock.withLock {
                // Only release notes this pulse still owns; a later pulse may have retriggered them.
                let release = fired.filter { self.soundingNotes[$0] == token }
                for pitch in release { self.soundingNotes.removeValue(forKey: pitch) }
                return (self.output, release)
            }
            for pitch in release { send?([0x80, pitch, 0]) }
        }
    }
}
