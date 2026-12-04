public enum VelocityMode: Int, CaseIterable {
    case fixed, firstContact, peak2ms, peak4ms

    public var windowMS: Int {
        switch self { case .peak2ms: return 2; case .peak4ms: return 4; default: return 0 }
    }

    public func velocity(peak: Int, threshold: Int) -> UInt8 {
        guard self != .fixed else { return 100 }
        return UInt8(1 + min(126, max(0, peak - threshold) * 126 / max(1, 4095 - threshold)))
    }
}
