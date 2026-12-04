/// Phase 1 uses fixed velocity so the bench can distinguish missing notes from calibration.
public struct PadBank {
    public private(set) var held = Set<Int>()
    public let press: Int
    public let release: Int

    public init(press: Int = 256, release: Int = 180) {
        precondition((1...4095).contains(press) && (0..<press).contains(release))
        self.press = press
        self.release = release
    }

    public static func note(_ pad: Int) -> UInt8 {
        precondition((0..<16).contains(pad))
        return UInt8(36 + 4 * (3 - pad / 4) + pad % 4)
    }

    public mutating func sample(_ pad: Int, pressure: Int) -> [UInt8]? {
        guard (0..<16).contains(pad), (0...4095).contains(pressure) else { return nil }
        if pressure >= press, held.insert(pad).inserted {
            return [0x90, Self.note(pad), 100]
        }
        if pressure <= release, held.remove(pad) != nil {
            return [0x80, Self.note(pad), 0]
        }
        return nil
    }

    public mutating func releaseAll() -> [[UInt8]] {
        defer { held.removeAll() }
        return held.sorted().map { [0x80, Self.note($0), 0] }
    }
}
