import Foundation

/// Per-pad physical bounce and retrigger filter for FSR pads.
///
/// Combines three guards without adding Note-On latency on idle pads:
/// 1. Hard rearm mask (`rearmMaskNS`): rejects mechanical bounce and firmware `0x1`/`0x2`
///    chatter immediately following release.
/// 2. Decaying retrigger envelope (`rearmMaskNS...retriggerDecayNS`): linearly decays an
///    elevated onset floor back to `pressLimit`, rejecting late light rebounds while allowing
///    intentional accents and fast rolls.
/// 3. Excursion freeze: once an excursion crosses `pressLimit` (or starts above `releaseLimit`
///    after a hardware Note-Off), its acceptance rule stays frozen until pressure drops back
///    `<= releaseLimit`. A rejected bounce can never trigger late on its falling tail when the
///    lockout timer expires, while a genuinely rising firm strike breaks through as soon as it
///    clears its frozen threshold.
public struct PadTriggerGate: Equatable {
    public enum Excursion: Equatable {
        /// Started inside the hard mask or during a hardware Note-Off tail; wait for release.
        case blocked
        /// Started inside the decay ramp; must reach this frozen pressure to trigger.
        case threshold(Int)
    }

    private struct PadState: Equatable {
        var lastReleaseNS: UInt64?
        var lastPeak: Int = 0
        var excursion: Excursion?
    }

    /// Pressure-only mask. Explicit new strikes after a clean release have a shorter guard.
    public var rearmMaskNS: UInt64
    /// End of the decaying retrigger-cancel envelope measured from release.
    public var retriggerDecayNS: UInt64
    /// Upper cap on the extra pressure margin required right after `rearmMaskNS`.
    public var maxRetriggerMargin: Int
    /// Sustained time `<= releaseLimit` required before a pressure-only drop releases a sounding pad.
    public var releaseDebounceNS: UInt64

    private var pads = [Int: PadState]()

    public init(rearmMaskNS: UInt64 = 22_000_000,
                retriggerDecayNS: UInt64 = 55_000_000,
                maxRetriggerMargin: Int = 600,
                releaseDebounceNS: UInt64 = 6_000_000) {
        self.rearmMaskNS = rearmMaskNS
        self.retriggerDecayNS = max(rearmMaskNS, retriggerDecayNS)
        self.maxRetriggerMargin = max(0, maxRetriggerMargin)
        self.releaseDebounceNS = releaseDebounceNS
    }

    /// Computes the required onset pressure at `elapsedNS` after the previous release.
    public func decayingThreshold(pressLimit: Int, lastPeak: Int, elapsedNS: UInt64) -> Int {
        guard elapsedNS < retriggerDecayNS, retriggerDecayNS > rearmMaskNS else { return pressLimit }
        let clampedElapsed = max(rearmMaskNS, elapsedNS)
        let span = Double(retriggerDecayNS - rearmMaskNS)
        let fraction = Double(retriggerDecayNS - clampedElapsed) / span
        let margin = min(maxRetriggerMargin, max(pressLimit * 2, lastPeak))
        return min(4095, pressLimit + Int((Double(margin) * fraction).rounded()))
    }

    /// Records a completed release from an active pad and optionally blocks its above-release tail.
    public mutating func recordRelease(_ pad: Int, peak: Int, pressure: Int, releaseLimit: Int,
                                       nowNS: UInt64, blockTail: Bool = false) {
        var state = pads[pad] ?? PadState()
        state.lastReleaseNS = nowNS
        state.lastPeak = max(0, peak)
        if blockTail && pressure > releaseLimit {
            state.excursion = .blocked
        } else if pressure <= releaseLimit {
            state.excursion = nil
        }
        pads[pad] = state
    }

    /// Keeps an already-idle pad blocked through trailing above-release samples without clobbering
    /// the original release timestamp or peak.
    public mutating func blockUntilRelease(_ pad: Int, pressure: Int, releaseLimit: Int) {
        guard pressure > releaseLimit else {
            pads[pad]?.excursion = nil
            return
        }
        var state = pads[pad] ?? PadState()
        state.excursion = .blocked
        pads[pad] = state
    }

    /// Evaluates a hardware sample on an idle pad and returns `true` when it should trigger an onset.
    public mutating func observeIdle(_ pad: Int, pressure: Int, pressLimit: Int, releaseLimit: Int,
                                     hardwareNoteOn: Bool, nowNS: UInt64) -> Bool {
        var state = pads[pad] ?? PadState()
        defer { pads[pad] = state }

        // Dropping to or below releaseLimit cleanly ends any prior bounce excursion or release tail.
        if pressure <= releaseLimit {
            state.excursion = nil
            return false
        }

        let elapsed: UInt64? = state.lastReleaseNS.map { nowNS >= $0 ? nowNS - $0 : 0 }

        // A fresh firmware edge after a clean release can be a very quiet second
        // stroke. Keep a short chatter guard, but do not scale it by the last accent.
        if hardwareNoteOn, pressure >= pressLimit, let elapsed,
           elapsed >= min(rearmMaskNS, 14_000_000), state.excursion != .blocked {
            state.excursion = nil
            return true
        }

        // After the hard mask elapses, a fresh hardware Note-On (0x1) may re-arm even if pressure
        // never fell all the way to <= releaseLimit after a prior hardware Note-Off.
        if hardwareNoteOn && state.excursion == .blocked {
            if let elapsed, elapsed < rearmMaskNS {
                return false
            }
            state.excursion = nil
        }

        if state.excursion == .blocked {
            return false
        }

        // Preserve the sensitivity's full hysteresis band on idle onsets.
        guard pressure >= pressLimit else {
            return false
        }

        if state.excursion == nil, let elapsed {
            if elapsed < rearmMaskNS {
                state.excursion = .blocked
                return false
            }
            let required = decayingThreshold(pressLimit: pressLimit, lastPeak: state.lastPeak, elapsedNS: elapsed)
            if required > pressLimit {
                state.excursion = .threshold(required)
            }
        }

        if case .threshold(let required) = state.excursion {
            guard pressure >= required else { return false }
        }

        state.excursion = nil
        return true
    }

    public mutating func reset(_ pad: Int) {
        pads.removeValue(forKey: pad)
    }

    public mutating func reset() {
        pads.removeAll()
    }
}
