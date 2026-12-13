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
        var explicitOnset: Bool
        let deadline: DispatchTime
        let timer: DispatchSourceTimer
    }

    private let lock = NSLock()
    private let timers = DispatchQueue(label: "mk3live.peak", qos: .userInteractive)
    private var bank = PadBank()
    private var response = PadResponse.default
    private let debounce: PadDebounce
    private var peaks = [Int: PeakState]()
    private var noteOnNS = [Int: UInt64]()
    private var activePeaks = [Int: Int]()
    private var recentStrikes = [Int: (timeNS: UInt64, peak: Int)]()
    private var deferredNotes: ([UInt8], [[UInt8]]?)?
    private var velocity = VelocityMode.defaultMode
    private var shifted = false
    private var levelNote: UInt8?
    private var onsetTimes = [Int: UInt64]()
    private var port: PerformancePort?
    /// Monotonic nanosecond clock (injectable for deterministic tests).
    var clock: () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    /// Fired immediately on initial pad contact (before peak window ends) for low-latency visual/LED feedback.
    var onTouchDown: ((Int) -> Void)?
    /// Fired if a pending touch is rejected (e.g. neighbor crosstalk) so immediate visual feedback can clear.
    var onTouchCancelled: ((Int) -> Void)?
    var onEdge: ((Int, Bool) -> Void)?
    var onShortcutEdge: (() -> Void)?
    var onShortcut: ((PadEvent, Int?) -> Void)?
    var onSend: (([UInt8], Int?) -> Void)?
    var onError: ((Error) -> Void)?

    /// Crosstalk tuning for physical hardware strikes.
    var crosstalkWindowNS: UInt64 = 4_000_000
    var crosstalkRatio: Double = 0.18
    var crosstalkSourceFloor: Int = 900
    var crosstalkVictimCeiling: Int = 350
    var aftertouchSettleNS: UInt64 = 25_000_000

    init() {
        debounce = PadDebounce(queue: timers, lock: lock)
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

    func setLevelNote(_ note: UInt8?) {
        lock.withLock {
            guard note != levelNote else { return }
            for pad in Array(peaks.keys) { finishPeak(pad, releaseIfDropped: true) }
            levelNote = note
        }
    }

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
            guard (0..<16).contains(pad), (0...4095).contains(pressure) else { return }
            let now = DispatchTime.now()
            let nowNS = clock()
            let pressLimit = bank.pressThreshold(for: pad)
            let releaseLimit = bank.releaseThreshold(for: pad)
            let hardwareNoteOff = PadDebounce.isNoteOff(flags: flags, hardware: hardware)

            if let peak = peaks[pad] {
                if !hardwareNoteOff && now < peak.deadline {
                    peaks[pad]?.lastPressure = pressure
                    if hardware && flags == 1 { peaks[pad]?.explicitOnset = true }
                    if pressure > peak.pressure {
                        peaks[pad]?.pressure = pressure
                        peaks[pad]?.samples += 1
                        return
                    }
                    // Early-peak detection: once pressure clearly drops past the crest, fire immediately
                    // instead of waiting out the rest of the peak window.
                    if peak.samples >= 2 && peak.pressure - pressure >= 32 {
                        finishPeak(pad, releaseIfDropped: false, nowNS: nowNS)
                        if bank.isDown(pad) && pressure <= releaseLimit {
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

            if bank.isDown(pad) {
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
                debounce.cancel(pad)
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
                onsetTimes.removeValue(forKey: pad)
                emit(pad, pressure: 0, shift: shifted, hardware: hardware, nowNS: nowNS)
                debounce.trigger.blockUntilRelease(pad, pressure: pressure, releaseLimit: releaseLimit)
                return
            }

            // Some pads report the hardware edge before crossing the pressure threshold.
            // Only carry it through the short rising edge of the same strike.
            if hardware && flags == 1 { onsetTimes[pad] = nowNS }
            let explicit = hardware && onsetTimes[pad].map { nowNS >= $0 && nowNS - $0 <= 8_000_000 } == true
            if pressure >= pressLimit || pressure == 0 || !explicit {
                onsetTimes.removeValue(forKey: pad)
            }
            if debounce.accepts(pad, pressure: pressure, press: pressLimit, release: releaseLimit,
                                flags: explicit ? 1 : flags, hardware: hardware, now: nowNS) {
                if velocity.windowMS > 0 && !shifted && levelNote == nil {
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
                                           hardware: hardware, explicitOnset: explicit,
                                           deadline: deadline, timer: timer)
                    timer.schedule(deadline: deadline, leeway: .nanoseconds(0))
                    timer.resume()
                    // Deliver visual/LED feedback right away instead of waiting for peak-window expiry.
                    onTouchDown?(pad)
                    return
                }
                if hardware && !explicit && !shifted && isCrosstalk(pad, peak: pressure, nowNS: nowNS) {
                    bank.suppressUntilRelease([pad])
                    return
                }
                emit(pad, pressure: pressure, shift: shifted, hardware: hardware, nowNS: nowNS)
            }
        }
    }

    private func handlePressureRelease(_ pad: Int, pressure: Int, releaseLimit: Int,
                                       hardware: Bool, nowNS: UInt64) {
        let immediate = debounce.shouldRelease(pad, hardware: hardware, noteOff: false, now: nowNS) { [weak self] in
            guard let self else { return }
            self.commitRelease(pad, pressure: 0, releaseLimit: self.bank.releaseThreshold(for: pad),
                               hardware: true, blockTail: false, nowNS: self.clock())
        }
        if immediate {
            commitRelease(pad, pressure: pressure, releaseLimit: releaseLimit, hardware: hardware, blockTail: false, nowNS: nowNS)
        }
    }

    private func commitRelease(_ pad: Int, pressure: Int, releaseLimit: Int,
                               hardware: Bool, blockTail: Bool, nowNS: UInt64) {
        let peak = activePeaks.removeValue(forKey: pad) ?? 0
        let wasDown = bank.isDown(pad)
        emit(pad, pressure: 0, shift: shifted, hardware: hardware, nowNS: nowNS)
        debounce.commit(pad, wasDown: wasDown, peak: peak, pressure: pressure, release: releaseLimit,
                        hardware: hardware, blockTail: blockTail, now: nowNS)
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
        if peak.hardware && !peak.explicitOnset && isCrosstalk(pad, peak: peak.pressure, nowNS: timestamp) {
            bank.suppressUntilRelease([pad])
            onTouchCancelled?(pad)
            if releaseIfDropped && peak.lastPressure <= bank.releaseThreshold(for: pad) {
                handlePressureRelease(pad, pressure: peak.lastPressure, releaseLimit: bank.releaseThreshold(for: pad),
                                      hardware: true, nowNS: timestamp)
            }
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
        let wasDown = bank.isDown(pad)
        let before = bank.isSounding(pad)
        // One drum, sixteen strengths. End an overlapping hit before retriggering
        // the same pitch. Its physical release must not cut off the newer note.
        if let levelNote, !shift, !wasDown, pressure >= bank.pressThreshold(for: pad) {
            for previous in bank.held where bank.soundingPitches(for: previous).contains(levelNote) {
                debounce.cancel(previous)
                emit(previous, pressure: 0, shift: false, hardware: hardware, nowNS: timestamp)
                bank.suppressUntilRelease([previous])
            }
        }
        let strength = levelNote == nil ? velocity.velocity(peak: pressure, response: response, pad: pad) : PadBank.level(pad)
        for event in bank.inputAll(pad, pressure: pressure, shift: shift, velocity: strength, levelNote: levelNote) {
            switch event {
            case .midi(let message): send(message, source: hardware ? pad : nil)
            case .shortcut: onShortcut?(event, hardware ? pad : nil)
            }
        }
        let after = bank.isSounding(pad)
        if !before && !after && wasDown != bank.isDown(pad) { onShortcutEdge?() }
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
            debounce.cancelAll()
            noteOnNS.removeAll()
            activePeaks.removeAll()
            recentStrikes.removeAll()
            onsetTimes.removeAll()
            debounce.trigger.reset()
            for message in bank.releaseAll(waitForRelease: waitForRelease) { send(message) }
            if let deferred = deferredNotes { bank.setNotes(deferred.0, chords: deferred.1); deferredNotes = nil }
        }
    }
}
