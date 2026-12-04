import Foundation

public struct BeatAnchor: Decodable, Equatable {
    public let ns: UInt64
    public let beat, tempo, start, end, pageStart, width: Double
    public let running: Bool

    public func hidPad(at now: UInt64, offset: Double) -> Int? {
        let elapsed = (Double(now) - (Double(ns) + offset)) / 1e9
        guard running, elapsed >= -0.05, elapsed < 0.65, end > start, width > 0, tempo > 0 else { return nil }
        let length = end - start
        let advance = beat - start + max(0, elapsed) * tempo / 60
        let position = start + advance - floor(advance / length) * length
        let index = floor((position - pageStart) / width)
        guard index >= 0 && index < 16 else { return nil }
        return PadBank.printedIndex(Int(index))
    }
}
