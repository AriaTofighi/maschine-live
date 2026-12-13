import Foundation

public enum VelocityCurve: Int, CaseIterable {
    case soft3, soft, soft1, linear, hard1, hard, hard3

    public static let defaultCurve = VelocityCurve.linear

    public var title: String {
        ["Soft 3", "Soft 2", "Soft 1", "Linear", "Hard 1", "Hard 2", "Hard 3"][rawValue]
    }

    /// Local approximations. Soft 2 and Hard 2 preserve the original curves.
    public var exponent: Double {
        [0.45, 0.60, 0.80, 1.0, 1.25, 1.65, 2.20][rawValue]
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

/// Continuous control through the four existing pressure profiles.
public struct PadSensitivity: RawRepresentable, Equatable, CaseIterable {
    public let rawValue: Int

    public init?(rawValue: Int) {
        guard (0...100).contains(rawValue) else { return nil }
        self.rawValue = rawValue
    }

    public static let low = Self(rawValue: 0)!
    public static let standard = Self(rawValue: 25)!
    public static let medium = Self(rawValue: 50)!
    public static let high = Self(rawValue: 100)!
    public static let defaultSensitivity = medium
    public static let allCases = (0...100).compactMap(Self.init(rawValue:))

    private func interpolate(_ low: Int, _ standard: Int, _ medium: Int, _ high: Int) -> Int {
        let (a, b, offset, span) = rawValue < 25 ? (low, standard, rawValue, 25)
            : rawValue < 50 ? (standard, medium, rawValue - 25, 25) : (medium, high, rawValue - 50, 50)
        return a + Int((Double((b - a) * offset) / Double(span)).rounded())
    }

    public var press: Int { interpolate(320, 256, 120, 64) }
    public var release: Int { interpolate(220, 180, 75, 40) }
    public var ceiling: Int { interpolate(4095, 4095, 3400, 2800) }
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
    public var fixedVelocity: UInt8 = 100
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
        guard self != .fixed else { return min(127, max(1, response.fixedVelocity)) }
        let threshold = response.pressThreshold(for: pad)
        let ceiling = max(threshold + 1, response.ceiling(for: pad))
        let norm = Double(max(0, peak - threshold)) / Double(ceiling - threshold)
        let shaped = response.curve.map(norm)
        return UInt8(1 + min(126, max(0, Int((shaped * 126.0).rounded()))))
    }
}
