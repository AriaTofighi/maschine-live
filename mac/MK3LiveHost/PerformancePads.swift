import Foundation
import PadKit
import PerformanceMIDI

/// Serializes strikes on the calling HID thread with timer expirations and desktop edits.
/// Callbacks made under this lock may enqueue UI work but must never wait for it.
final class PerformancePads {
    private struct PeakState {
        var pressure: Int
        var lastPressure: Int
        var samples: Int
        let hardware: Bool
        let startedAt: UInt64
        let deadline: DispatchTime
        let timer: DispatchSourceTimer
    }

    private struct ReleaseState {
        let startedAt: UInt64
        let deadline: DispatchTime
        let timer: DispatchSourceTimer
    }

    private let lock = NSLock()
    private let timers = DispatchQueue(label: "mk3live.peak", qos: .userInteractive)
    private var bank = PadBank()
    private var response = PadResponse.default
    private var gate = PadTriggerGate()
    private var peaks = [Int: PeakState]()
    private var pendingReleases = [Int: ReleaseState]()
    private var noteOnNS = [Int: UInt64]()
    private var activePeaks = [Int: Int]()
    private var recentStrikes = [Int: (timeNS: UInt64, peak: Int)]()
    private var deferredNotes: ([UInt8], [[UInt8]]?)?
    private var velocity = VelocityMode.defaultMode
    private var shifted = false
    private var port: PerformancePort?
    /// Monotonic nanosecond clock (injectable for deterministic tests).
    var clock: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    /// Fired immediately on initial pad contact (before peak window ends) for low-latency visual/LED feedback.
    var onTouchDown: ((Int) -> Void)?
    /// Fired if a pending touch is rejected (e.g. neighbor crosstalk) so immediate visual feedback can clear.
    var onTouchCancelled: ((Int) -> Void)?
    var onEdge: ((Int, Bool) -> Void)?
    var onShortcut: ((PadEvent, Int?) -> Void)?
    var onSend: (([UInt8], Int?) -> Void)?
    var onError: ((Error) -> Void)?

    /// Hardware bounce, release-debounce & crosstalk tuning (only applied to physical hardware strikes).
    var rearmLockoutNS: UInt64 {
        get { lock.withLock { gate.rearmMaskNS } }
        set { lock.withLock { gate.rearmMaskNS = newValue; gate.retriggerDecayNS = max(newValue, gate.retriggerDecayNS) } }
    }
    var retriggerDecayNS: UInt64 {
        get { lock.withLock { gate.retriggerDecayNS } }
        set { lock.withLock { gate.retriggerDecayNS = max(gate.rearmMaskNS, newValue) } }
    }
    var releaseDebounceNS: UInt64 {
        get { lock.withLock { gate.releaseDebounceNS } }
        set { lock.withLock { gate.releaseDebounceNS = newValue } }
    }
    var crosstalkWindowNS: UInt64 = 4_000_000
    var crosstalkRatio: Double = 0.18
    var crosstalkSourceFloor: Int = 900
    var crosstalkVictimCeiling: Int = 350
    var aftertouchSettleNS: UInt64 = 25_000_000

    init() {
        bank.apply(response)
    }

    var snapshot: PadBank { lock.withLock { bank } }
    var currentResponse: PadResponse { lock.withLock { response } }
    var busy: Bool { lock.withLock { !peaks.isEmpty || !bank.held.isEmpty } }

    /// Single-lock snapshot for main-thread UI/LED refreshes.
    var uiState: (bank: PadBank, busy: Bool, peaking: Set<Int>) {
        lock.withLock { (bank, !peaks.isEmpty || !bank.held.isEmpty, Set(peaks.keys)) }
    }

    func setPort(_ value: PerformancePort?) { lock.withLock { port = value } }
    func setShift(_ value: Bool) { lock.withLock { shifted = value } }

    func setVelocity(_ value: VelocityMode) {
        lock.withLock {
            for pad in Array(peaks.keys) { finishPeak(pad, releaseIfDropped: true) }
            velocity = value
        }
    }

    func setResponse(_ value: PadResponse) {
        lock.withLock {
            for pad in Array(peaks.keys) { finishPeak(pad, releaseIfDropped: true) }
            response = value
            bank.apply(value)
        }
    }

    func bind(_ notes: [UInt8], chords: [[UInt8]]? = nil, deferWhileHeld: Bool) -> Bool {
        lock.withLock {
            if deferWhileHeld && (!bank.held.isEmpty || !peaks.isEmpty) {
                deferredNotes = (notes, chords)
                return false
            }
            deferredNotes = nil
            bank.setNotes(notes, chords: chords)
            return true
        }
    }

    func sample(_ pad: Int, pressure: Int, flags: Int = 0, hardware: Bool = false) {
        lock.withLock {
            let now = DispatchTime.now()
            let nowNS = clock()
            let pressLimit = bank.pressThreshold(for: pad)
            let releaseLimit = bank.releaseThreshold(for: pad)
            // MK3 HID report 0x02 upper nibble: 0x1 = hardware Note-On, 0x2/0x3 = hardware Note-Off.
            // Keep onset at the full pressLimit (preserving the full hysteresis band above releaseLimit)
            // so light taps cannot chatter across a narrowed threshold margin.
            let hardwareNoteOn = hardware && flags == 0x1 && pressure >= pressLimit
            let hardwareNoteOff = hardware && (flags == 0x2 || flags == 0x3)

            if let peak = peaks[pad] {
                if !hardwareNoteOff && now < peak.deadline {
                    peaks[pad]?.lastPressure = pressure
                    if pressure > peak.pressure {
                        peaks[pad]?.pressure = pressure
                        peaks[pad]?.samples += 1
                        return
                    }
                    // Early-peak detection: once pressure clearly drops past the crest, fire immediately
                    // instead of waiting out the rest of the peak window.
                    if peak.samples >= 2 && peak.pressure - pressure >= 32 {
                        finishPeak(pad, releaseIfDropped: false, nowNS: nowNS)
                        if bank.isSounding(pad) && pressure <= releaseLimit {
                            handlePressureRelease(pad, pressure: pressure, releaseLimit: releaseLimit,
                                                  hardware: hardware, nowNS: nowNS)
                        }
                        return
                    }
                    // Stay in the peak window across transient sub-release contact glitches so a light
                    // graze cannot flush a 0 ms ghost Note-On + Note-Off before the finger lands.
                    peaks[pad]?.samples += 1
                    return
                }
                finishPeak(pad, releaseIfDropped: false, nowNS: nowNS)
                if hardwareNoteOff {
                    commitRelease(pad, pressure: pressure, releaseLimit: releaseLimit,
                                  hardware: hardware, blockTail: true, nowNS: nowNS)
                    return
                }
                if pressure <= releaseLimit {
                    handlePressureRelease(pad, pressure: pressure, releaseLimit: releaseLimit,
                                          hardware: hardware, nowNS: nowNS)
                    return
                }
            }

            if bank.isSounding(pad) {
                if hardwareNoteOff {
                    commitRelease(pad, pressure: pressure, releaseLimit: releaseLimit,
                                  hardware: hardware, blockTail: true, nowNS: nowNS)
                    return
                }
                if pressure <= releaseLimit {
                    handlePressureRelease(pad, pressure: pressure, releaseLimit: releaseLimit,
                                          hardware: hardware, nowNS: nowNS)
                    return
                }
                cancelPendingRelease(pad)
                activePeaks[pad] = max(activePeaks[pad] ?? 0, pressure)
                if response.aftertouch,
                   let started = noteOnNS[pad],
                   nowNS >= started && nowNS - started >= aftertouchSettleNS {
                    let level = response.aftertouchValue(pressure: pressure, pad: pad)
                    for message in bank.aftertouchAll(pad, value: level) {
                        send(message, source: hardware ? pad : nil)
                    }
                }
                return
            }

            if hardwareNoteOff {
                emit(pad, pressure: 0, shift: shifted, hardware: hardware, nowNS: nowNS)
                gate.blockUntilRelease(pad, pressure: pressure, releaseLimit: releaseLimit)
                return
            }

            if bank.isDown(pad) {
                if hardware {
                    _ = gate.observeIdle(pad, pressure: pressure, pressLimit: pressLimit,
                                         releaseLimit: releaseLimit, hardwareNoteOn: false, nowNS: nowNS)
                }
                emit(pad, pressure: pressure, shift: shifted, hardware: hardware, nowNS: nowNS)
                return
            }

            let triggersOnset: Bool
            if hardware {
                triggersOnset = gate.observeIdle(pad, pressure: pressure, pressLimit: pressLimit,
                                                 releaseLimit: releaseLimit,
                                                 hardwareNoteOn: hardwareNoteOn, nowNS: nowNS)
            } else {
                triggersOnset = pressure >= pressLimit
            }

            let shortcut = shifted && (pad == 12 || pad == 13)
            if triggersOnset {
                if velocity.windowMS > 0 && !shortcut {
                    let timer = DispatchSource.makeTimerSource(flags: .strict, queue: timers)
                    let deadline = now + .milliseconds(velocity.windowMS)
                    timer.setEventHandler { [weak self] in
                        guard let self else { return }
                        self.lock.withLock {
                            if self.peaks[pad]?.deadline == deadline {
                                self.finishPeak(pad, releaseIfDropped: true)
                            }
                        }
                    }
                    peaks[pad] = PeakState(pressure: pressure, lastPressure: pressure, samples: 1,
                                           hardware: hardware, startedAt: nowNS,
                                           deadline: deadline, timer: timer)
                    timer.schedule(deadline: deadline, leeway: .nanoseconds(0))
                    timer.resume()
                    // Deliver visual/LED feedback right away instead of waiting for peak-window expiry.
                    onTouchDown?(pad)
                    return
                }
                emit(pad, pressure: pressure, shift: shifted, hardware: hardware, nowNS: nowNS)
            }
        }
    }

    private func cancelPendingRelease(_ pad: Int) {
        if let pending = pendingReleases.removeValue(forKey: pad) {
            pending.timer.cancel()
        }
    }

    private func handlePressureRelease(_ pad: Int, pressure: Int, releaseLimit: Int,
                                       hardware: Bool, nowNS: UInt64) {
        guard hardware && gate.releaseDebounceNS > 0 else {
            commitRelease(pad, pressure: pressure, releaseLimit: releaseLimit,
                          hardware: hardware, blockTail: false, nowNS: nowNS)
            return
        }
        if let pending = pendingReleases[pad] {
            if nowNS >= pending.startedAt && nowNS - pending.startedAt >= gate.releaseDebounceNS {
                commitRelease(pad, pressure: pressure, releaseLimit: releaseLimit,
                              hardware: hardware, blockTail: false, nowNS: nowNS)
            }
            return
        }
        let timer = DispatchSource.makeTimerSource(flags: .strict, queue: timers)
        let deadline = DispatchTime.now() + .nanoseconds(Int(gate.releaseDebounceNS))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.lock.withLock {
                guard self.pendingReleases[pad]?.deadline == deadline else { return }
                let currentRelease = self.bank.releaseThreshold(for: pad)
                self.commitRelease(pad, pressure: 0, releaseLimit: currentRelease,
                                   hardware: true, blockTail: false, nowNS: self.clock())
            }
        }
        pendingReleases[pad] = ReleaseState(startedAt: nowNS, deadline: deadline, timer: timer)
        timer.schedule(deadline: deadline, leeway: .nanoseconds(0))
        timer.resume()
    }

    private func commitRelease(_ pad: Int, pressure: Int, releaseLimit: Int,
                               hardware: Bool, blockTail: Bool, nowNS: UInt64) {
        cancelPendingRelease(pad)
        let peak = activePeaks[pad] ?? 0
        let wasSounding = bank.isSounding(pad)
        emit(pad, pressure: 0, shift: shifted, hardware: hardware, nowNS: nowNS)
        if hardware {
            if wasSounding {
                gate.recordRelease(pad, peak: peak, pressure: pressure,
                                   releaseLimit: releaseLimit, nowNS: nowNS, blockTail: blockTail)
            } else if blockTail {
                gate.blockUntilRelease(pad, pressure: pressure, releaseLimit: releaseLimit)
            }
        }
    }

    private func isCrosstalk(_ pad: Int, peak: Int, nowNS: UInt64) -> Bool {
        guard peak < crosstalkVictimCeiling else { return false }
        for (source, hit) in recentStrikes where PadBank.areAdjacent(pad, source) {
            if nowNS >= hit.timeNS && nowNS - hit.timeNS <= crosstalkWindowNS &&
               Double(peak) <= Double(hit.peak) * crosstalkRatio {
                return true
            }
        }
        return false
    }

    private func finishPeak(_ pad: Int, releaseIfDropped: Bool = false, nowNS: UInt64? = nil) {
        guard let peak = peaks.removeValue(forKey: pad) else { return }
        peak.timer.cancel()
        let timestamp = nowNS ?? clock()
        if peak.hardware && isCrosstalk(pad, peak: peak.pressure, nowNS: timestamp) {
            bank.suppressUntilRelease([pad])
            onTouchCancelled?(pad)
            return
        }
        emit(pad, pressure: peak.pressure, shift: false, hardware: peak.hardware,
             fromPeak: true, nowNS: timestamp)
        if releaseIfDropped && bank.isSounding(pad) {
            let releaseLimit = bank.releaseThreshold(for: pad)
            if peak.lastPressure <= releaseLimit {
                handlePressureRelease(pad, pressure: peak.lastPressure, releaseLimit: releaseLimit,
                                      hardware: peak.hardware, nowNS: timestamp)
            }
        }
    }

    private func emit(_ pad: Int, pressure: Int, shift: Bool, hardware: Bool,
                      fromPeak: Bool = false, nowNS: UInt64? = nil) {
        let timestamp = nowNS ?? clock()
        let before = bank.isSounding(pad)
        if !before && hardware && pressure >= bank.pressThreshold(for: pad) &&
           isCrosstalk(pad, peak: pressure, nowNS: timestamp) {
            bank.suppressUntilRelease([pad])
            return
        }
        let strength = velocity.velocity(peak: pressure, response: response, pad: pad)
        for event in bank.inputAll(pad, pressure: pressure, shift: shift, velocity: strength) {
            switch event {
            case .midi(let message): send(message, source: hardware ? pad : nil)
            case .undo, .redo: onShortcut?(event, hardware ? pad : nil)
            }
        }
        let after = bank.isSounding(pad)
        if before != after {
            if after {
                noteOnNS[pad] = timestamp
                activePeaks[pad] = max(activePeaks[pad] ?? 0, pressure)
                if hardware && pressure >= crosstalkSourceFloor {
                    recentStrikes[pad] = (timestamp, pressure)
                }
                if !fromPeak { onTouchDown?(pad) }
            } else {
                noteOnNS.removeValue(forKey: pad)
                activePeaks.removeValue(forKey: pad)
            }
            if let deferred = deferredNotes, peaks.isEmpty && bank.held.isEmpty {
                bank.setNotes(deferred.0, chords: deferred.1)
                deferredNotes = nil
            }
            onEdge?(pad, after)
        }
    }

    private func send(_ message: [UInt8], source: Int? = nil) {
        do {
            guard let port else { return }
            try port.send(message)
            onSend?(message, source)
        } catch { onError?(error) }
    }

    func release(waitForRelease: Bool = false) {
        lock.withLock {
            if waitForRelease { bank.suppressUntilRelease(Array(peaks.keys)) }
            for peak in peaks.values { peak.timer.cancel() }
            peaks.removeAll()
            for pending in pendingReleases.values { pending.timer.cancel() }
            pendingReleases.removeAll()
            noteOnNS.removeAll()
            activePeaks.removeAll()
            gate.reset()
            for message in bank.releaseAll(waitForRelease: waitForRelease) { send(message) }
            if let deferred = deferredNotes { bank.setNotes(deferred.0, chords: deferred.1); deferredNotes = nil }
        }
    }
}
