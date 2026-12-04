import Foundation

/// A parsed MK3 input event, always delivered on the main thread.
///
/// The `description` of a ``button(_:_:)`` event uses ``MK3Button/name``, which is currently
/// in Chinese for descriptive buttons; use ``MK3Button/identifier`` for stable English keys.
public enum MK3Event: Equatable, Sendable {
    /// A button was pressed (`true`) or released (`false`).
    case button(MK3Button, Bool)
    /// A pad was pressed: pad index 0-15 (HID index 0 is top-left, row by row, left to right and
    /// top to bottom) and pressure 0-4095.
    case padDown(Int, Int)
    /// A pad was released.
    case padUp(Int)
    /// A pad's pressure changed (aftertouch), 0-4095.
    case padPressure(Int, Int)
    /// A knob moved: 0-7 are the knobs below the displays; 8, 9, and 10 are the top MIC IN,
    /// headphones, and master volume knobs. The value is a virtual absolute value 0-127 maintained
    /// by the parser (the knobs themselves are endless, wrapping encoders; one full turn ≈ 0→127).
    case knobAbsolute(Int, Int)
    /// The 4D encoder turned by one step (±1).
    case encoder(Int)
    /// The touch strip: a 14-bit position 0-16383 (after dynamic calibration), or `nil` when released.
    case strip(Int?)
}

extension MK3Event: CustomStringConvertible {
    public var description: String {
        switch self {
        case .button(let b, let down): return "\(b.name) \(down ? "▼" : "▲")"
        case .padDown(let i, let p): return "PAD \(i + 1) ▼ \(p)"
        case .padUp(let i): return "PAD \(i + 1) ▲"
        case .padPressure(let i, let p): return "PAD \(i + 1) ≈ \(p)"
        case .knobAbsolute(let i, let v): return "KNOB \(i + 1) = \(v)"
        case .encoder(let d): return "4D \(d > 0 ? "+" : "-")"
        case .strip(let v): return v.map { "STRIP \($0)" } ?? "STRIP ▲"
        }
    }
}
