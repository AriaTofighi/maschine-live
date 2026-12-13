import Foundation

public enum VelocityCurve: Int, CaseIterable {
    case soft, linear, hard

    public static let defaultCurve = VelocityCurve.linear

    public var title: String {
        switch self {
        case .soft: return "Soft"
        case .linear: return "Linear"
        case .hard: return "Hard"
        }
    }

    /// Power exponent applied to normalized [0, 1] pad force.
    /// Soft (< 1) lifts light/medium strikes; Hard (> 1) reserves high velocities for firm strikes.
    public var exponent: Double {
        switch self {
        case .soft: return 0.60
        case .linear: return 1.0
        case .hard: return 1.65
        }
    }

    public func map(_ normalized: Double) -> Double {
        let clamped = min(1.0, max(0.0, normalized))
        if self == .linear { return clamped }
        return pow(clamped, exponent)
    }

    public func invert(_ shaped: Double) -> Double {
        let clamped = min(1.0, max(0.0, shaped))
        if self == .linear { return clamped }
        return pow(clamped, 1.0 / exponent)
    }
}

public enum PadSensitivity: Int, CaseIterable {
    case high, medium, standard, low

    public static let defaultSensitivity = PadSensitivity.medium

    public var title: String {
        switch self {
        case .high: return "High"
        case .medium: return "Medium"
        case .standard: return "Standard"
        case .low: return "Low"
        }
    }

    /// 12-bit pressure threshold to trigger note-on (0–4095).
    public var press: Int {
        switch self {
        case .high: return 64
        case .medium: return 120
        case .standard: return 256
        case .low: return 320
        }
    }

    /// 12-bit pressure threshold to trigger note-off (0–4095, strictly below `press`).
    public var release: Int {
        switch self {
        case .high: return 40
        case .medium: return 75
        case .standard: return 180
        case .low: return 220
        }
    }

    /// 12-bit peak pressure that maps to MIDI velocity 127.
    public var ceiling: Int {
        switch self {
        case .high: return 2800
        case .medium: return 3400
        case .standard: return 4095
        case .low: return 4095
        }
    }
}

/// Optional per-pad threshold and ceiling calibration (16 entries in HID order).
public struct PadCalibration: Equatable {
    public var press: [Int]
    public var release: [Int]
    public var ceiling: [Int]

    public init(press: [Int], release: [Int], ceiling: [Int]) {
        precondition(press.count == 16 && release.count == 16 && ceiling.count == 16)
        for i in 0..<16 {
            precondition((1...4095).contains(press[i]) && (0..<press[i]).contains(release[i]) &&
                         (press[i]...4095).contains(ceiling[i]))
        }
        self.press = press
        self.release = release
        self.ceiling = ceiling
    }
}

extension PadCalibration {
    func threshold(_ key: KeyPath<PadCalibration, [Int]>, pad: Int) -> Int? {
        let values = self[keyPath: key]
        return values.indices.contains(pad) ? values[pad] : nil
    }
}

public struct PadResponse: Equatable {
    public var sensitivity: PadSensitivity
    public var curve: VelocityCurve
    public var aftertouch: Bool
    public var calibration: PadCalibration?

    public static let `default` = PadResponse()

    public init(sensitivity: PadSensitivity = .defaultSensitivity,
                curve: VelocityCurve = .defaultCurve,
                aftertouch: Bool = true,
                calibration: PadCalibration? = nil) {
        self.sensitivity = sensitivity
        self.curve = curve
        self.aftertouch = aftertouch
        self.calibration = calibration
    }

    public func pressThreshold(for pad: Int) -> Int {
        calibration?.threshold(\.press, pad: pad) ?? sensitivity.press
    }

    public func releaseThreshold(for pad: Int) -> Int {
        calibration?.threshold(\.release, pad: pad) ?? sensitivity.release
    }

    public func ceiling(for pad: Int) -> Int {
        calibration?.threshold(\.ceiling, pad: pad) ?? sensitivity.ceiling
    }

    /// Computes a simulated 12-bit pressure that maps to `velocity` under the current response.
    public func pressure(forVelocity velocity: UInt8, pad: Int = 0) -> Int {
        let floor = pressThreshold(for: pad)
        let top = max(floor + 1, ceiling(for: pad))
        let shaped = Double(max(1, min(127, Int(velocity))) - 1) / 126.0
        let linear = curve.invert(shaped)
        return min(4095, max(floor, floor + Int((linear * Double(top - floor)).rounded())))
    }

    /// Maps continuous held pressure to 7-bit polyphonic aftertouch (0–127).
    public func aftertouchValue(pressure: Int, pad: Int) -> UInt8 {
        let floor = releaseThreshold(for: pad)
        let top = max(floor + 1, ceiling(for: pad))
        let norm = Double(max(0, pressure - floor)) / Double(top - floor)
        let shaped = curve.map(norm)
        return UInt8(min(127, max(0, Int((shaped * 127.0).rounded()))))
    }
}

public enum VelocityMode: Int, CaseIterable {
    case fixed, firstContact, peak2ms, peak4ms, peak8ms

    public static let defaultMode = VelocityMode.peak4ms

    public var title: String {
        switch self {
        case .fixed: return "Fixed"
        case .firstContact: return "First Contact"
        case .peak2ms: return "Peak · 2 ms"
        case .peak4ms: return "Peak · 4 ms"
        case .peak8ms: return "Peak · 8 ms"
        }
    }

    public var windowMS: Int {
        switch self {
        case .peak2ms: return 2
        case .peak4ms: return 4
        case .peak8ms: return 8
        default: return 0
        }
    }

    public func velocity(peak: Int, threshold: Int) -> UInt8 {
        guard self != .fixed else { return 100 }
        return UInt8(1 + min(126, max(0, peak - threshold) * 126 / max(1, 4095 - threshold)))
    }

    public func velocity(peak: Int, response: PadResponse, pad: Int = 0) -> UInt8 {
        guard self != .fixed else { return 100 }
        let threshold = response.pressThreshold(for: pad)
        let ceiling = max(threshold + 1, response.ceiling(for: pad))
        let norm = Double(max(0, peak - threshold)) / Double(ceiling - threshold)
        let shaped = response.curve.map(norm)
        return UInt8(1 + min(126, max(0, Int((shaped * 126.0).rounded()))))
    }
}
