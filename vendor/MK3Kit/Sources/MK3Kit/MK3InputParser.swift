import Foundation

/// A parser for MK3 input reports.
///
/// Pure logic with no IOKit dependency: it is unit-testable and works with any HID transport stack.
///
/// - Report 0x01 (41-byte bare payload): the button bitmap (bytes 1-10), the 4D encoder
///   (low 4 bits of byte 11, cycling), the eight knobs below the displays (bytes 12-27, 16-bit LE),
///   the first touch point of the touch strip (bytes 30-31), and the three small top knobs
///   (bytes 36-41).
/// - Report 0x02 (63-byte bare payload): up to 21 groups of
///   `[pad index, noise | pressure high 4 bits, pressure low 8 bits]`; an all-zero triplet after the first
///   entry terminates the report.
///
/// Built-in lessons from real hardware:
/// - The first frame only records the button baseline and emits no events (avoiding spurious
///   triggers at the moment of connection).
/// - The knobs are wrapping encoders whose range adapts to observed values (≈1000 / 1024 / 4096),
///   with a ±1 raw dead zone and 0.75 CC of hysteresis.
/// - The touch strip does not cover the full 0-1024 range, so min/max are calibrated dynamically.
/// - Pad pressure is 12-bit; press and release are decided with hysteresis around a threshold of 256.
public struct MK3InputParser {
    public var onPadSample: ((Int, Int) -> Void)?
    /// Raw pad sample including the hardware firmware's upper 4-bit event flag nibble (`(byte1 & 0xF0) >> 4`):
    /// `(padIndex, pressure12Bit, eventFlags)`.
    public var onPadRawSample: ((Int, Int, Int) -> Void)?
    /// Knob index, wrap-corrected raw delta, and estimated units per turn.
    public var onKnobDelta: ((Int, Int, Int) -> Void)?
    private var buttonBytes = [UInt8](repeating: 0, count: 11)   // indices 1…10
    private var heldAtConnect = [UInt8](repeating: 0, count: 11)
    private var buttonsSeeded = false
    private var stepperValue: Int?
    // 0-7 = the eight knobs below the displays; 8/9/10 = the small top MIC IN / headphones / master volume knobs
    private var knobRaw = [Int?](repeating: nil, count: 11)
    private var knobAcc = [Double](repeating: 64, count: 11)      // virtual absolute 0…127
    private var knobLastCC = [Int](repeating: 64, count: 11)
    private var knobSpans = [Int](repeating: 1000, count: 11)
    private var stripRaw = 0
    private var stripMin = 60
    private var stripMax = 960
    /// The current pressure of the 16 pads (0 = not pressed).
    public private(set) var padPressure = [Int](repeating: 0, count: 16)

    /// The pad press threshold (12-bit pressure).
    public static let pressThreshold = 256

    /// The bare payload lengths of reports 0x01 / 0x02 (excluding the report ID).
    public static let bareLength01 = 41
    public static let bareLength02 = 63

    public init() {}

    /// Prime the freshly attached device without forwarding events. An incomplete
    /// read leaves the first incoming report responsible for the baseline.
    mutating func seedConnectionReport(_ report: [UInt8]) -> Bool {
        guard !buttonsSeeded, report.count == Self.bareLength01 ||
                (report.count == Self.bareLength01 + 1 && report.first == 0x01) else { return false }
        _ = parse(reportID: 0x01, bytes: report)
        return buttonsSeeded
    }

    /// Resets to the just-connected state (knob virtual values return to center; the button baseline is re-sampled).
    public mutating func reset() {
        let samples = onPadSample
        let rawSamples = onPadRawSample
        let deltas = onKnobDelta
        self = MK3InputParser()
        onPadSample = samples
        onPadRawSample = rawSamples
        onKnobDelta = deltas
    }

    /// The current virtual absolute values of the 11 knobs (0-127; 0-7 below the displays, 8-10 the small top knobs).
    public var knobValues: [Int] { knobLastCC }

    /// Sets the virtual absolute value of knob `i` to `value` (0-127); subsequent turns accumulate from there.
    ///
    /// Typical use: when a knob takes over the system volume, first set it to the current volume so the
    /// value doesn't jump as soon as the knob is touched.
    public mutating func setKnobValue(_ i: Int, _ value: Int) {
        guard i >= 0, i < knobAcc.count else { return }
        let v = max(0, min(127, value))
        knobAcc[i] = Double(v)
        knobLastCC[i] = v
    }

    /// The general entry point: accepts a buffer with or without the report ID prefix.
    ///
    /// The prefix is detected by length, because checking the first byte would collide with button bits.
    /// Returns an empty array for an unknown report ID.
    public mutating func parse(reportID id: UInt8, bytes: [UInt8]) -> [MK3Event] {
        var events: [MK3Event] = []
        bytes.withUnsafeBufferPointer { parse(reportID: id, bytes: $0, into: &events) }
        return events
    }

    mutating func parse(reportID id: UInt8, bytes: UnsafeBufferPointer<UInt8>, into events: inout [MK3Event]) {
        let length: Int
        switch id {
        case 1: length = Self.bareLength01
        case 2: length = Self.bareLength02
        default: return
        }
        let prefixed = bytes.count == length + 1 || (bytes.count != length && bytes.first == id)
        guard !prefixed || bytes.first == id else { return }
        let payload = UnsafeBufferPointer(rebasing: bytes.dropFirst(prefixed ? 1 : 0))
        if id == 1 { buttons(payload, into: &events) }
        else { pads(payload, into: &events) }
    }

    /// Parses an explicitly prefixed button report.
    public mutating func parseReport01(_ data: [UInt8]) -> [MK3Event] {
        guard data.first == 1 else { return [] }
        var events: [MK3Event] = []
        data.withUnsafeBufferPointer { buttons(UnsafeBufferPointer(rebasing: $0.dropFirst()), into: &events) }
        return events
    }

    private mutating func buttons(_ data: UnsafeBufferPointer<UInt8>, into out: inout [MK3Event]) {
        guard data.count >= 33 else { return }
        // Ignore buttons already held at attachment through their first release.
        for byteAddr in 1...10 {
            let old = buttonBytes[byteAddr]
            let new = data[byteAddr - 1]
            if !buttonsSeeded {
                heldAtConnect[byteAddr] = new
            } else if old != new {
                let changed = (old ^ new) & ~heldAtConnect[byteAddr]
                heldAtConnect[byteAddr] &= new
                for bit in 0..<8 where changed & (1 << bit) != 0 {
                    let id = (byteAddr - 1) * 8 + bit
                    // Skip status bits: pedal connected (1.1) and microphone connected (5.0).
                    if id == 1 || id == 32 { continue }
                    guard let button = MK3Button(rawValue: id) else { continue }
                    out.append(.button(button, new & (1 << bit) != 0))
                }
            }
            buttonBytes[byteAddr] = new
        }
        buttonsSeeded = true

        // 4D encoder: a 4-bit cycling counter 0-15 that increments clockwise.
        // The shortest path mod 16 is the real step count (a fast turn can skip 2+ steps in one
        // report); emit one ±1 per step. A difference of exactly 8 has no discernible direction,
        // so it follows the sign of the raw difference (extremely rare).
        let step = Int(data[10] & 0x0F)
        if let prev = stepperValue, prev != step {
            var delta = step - prev
            if delta > 8 { delta -= 16 } else if delta < -8 { delta += 16 }
            let dir = delta > 0 ? 1 : -1
            for _ in 0..<abs(delta) { out.append(.encoder(dir)) }
        }
        stepperValue = step

        // The eight knobs below the displays + the three small top knobs: 16-bit LE, wrapping range
        // (span learned dynamically); one full turn ≈ the full CC range.
        for i in 0..<11 {
            let lsb = i < 8 ? (11 + i * 2) : (35 + (i - 8) * 2)
            guard lsb + 1 < data.count else { break }
            let raw = Int(data[lsb]) | (Int(data[lsb + 1]) << 8)
            guard raw < 4096 else { continue }
            let knobSpan = max(knobSpans[i], raw < 1000 ? 1000 : (raw < 1024 ? 1024 : 4096))
            knobSpans[i] = knobSpan
            guard let prev = knobRaw[i] else { knobRaw[i] = raw; continue }
            var delta = raw - prev
            if delta > knobSpan / 2 { delta -= knobSpan }
            if delta < -knobSpan / 2 { delta += knobSpan }
            // Keep the last accepted position so slow, deliberate one-count turns accumulate.
            guard abs(delta) >= 2 else { continue }
            knobRaw[i] = raw
            onKnobDelta?(i, delta, knobSpan)
            knobAcc[i] = max(0, min(127, knobAcc[i] + Double(delta) * 127.0 / Double(knobSpan)))
            let cc = Int(knobAcc[i].rounded())
            // Hysteresis: emit only when far enough from the last emitted value, to avoid flickering at rounding boundaries.
            if cc != knobLastCC[i], abs(knobAcc[i] - Double(knobLastCC[i])) >= 0.75 {
                knobLastCC[i] = cc
                out.append(.knobAbsolute(i, cc))
            }
        }

        // Touch strip (first touch point): 0 = no touch; the range is calibrated dynamically and normalized to 14 bits.
        let raw = Int(data[29]) | (Int(data[30]) << 8)
        if raw != stripRaw, raw == 0 || stripRaw == 0 || abs(raw - stripRaw) >= 3 {
            stripRaw = raw
            if raw == 0 {
                out.append(.strip(nil))
            } else if raw < 8192 {
                if raw < stripMin { stripMin = raw }
                if raw > stripMax { stripMax = raw }
                let norm = Double(raw - stripMin) / Double(max(1, stripMax - stripMin))
                out.append(.strip(Int((min(1, max(0, norm)) * 16383).rounded())))
            }
        }

    }

    /// Parses an explicitly prefixed pad report.
    public mutating func parseReport02(_ data: [UInt8]) -> [MK3Event] {
        guard data.first == 2 else { return [] }
        var events: [MK3Event] = []
        data.withUnsafeBufferPointer { pads(UnsafeBufferPointer(rebasing: $0.dropFirst()), into: &events) }
        return events
    }

    private mutating func pads(_ data: UnsafeBufferPointer<UInt8>, into out: inout [MK3Event]) {
        var offset = 0
        var rep = 0
        while rep < 21, offset + 2 < data.count {
            let index = Int(data[offset])
            let flags = Int((data[offset + 1] & 0xF0) >> 4)
            let pressure = (Int(data[offset + 1] & 0x0F) << 8) | Int(data[offset + 2])
            if rep != 0 && index == 0 && data[offset + 1] == 0 && data[offset + 2] == 0 { break }
            guard index < 16 else { offset += 3; rep += 1; continue }

            onPadRawSample?(index, pressure, flags)
            onPadSample?(index, pressure)
            let wasPressed = padPressure[index] > Self.pressThreshold
            if pressure <= Self.pressThreshold {
                padPressure[index] = 0
                if wasPressed { out.append(.padUp(index)) }
            } else {
                padPressure[index] = pressure
                if !wasPressed {
                    out.append(.padDown(index, pressure))
                } else {
                    out.append(.padPressure(index, pressure))
                }
            }
            offset += 3
            rep += 1
        }
    }
}
