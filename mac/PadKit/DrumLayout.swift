/// A snapshot of the visible rack. Pads are in printed order, starting at the bottom left.
public struct DrumLayout: Decodable, Equatable {
    public struct Pad: Decodable, Equatable {
        public let note: UInt8
        public let name: String
        public let occupied: Bool
        public let selected: Bool
        public let muted: Bool
        public let solo: Bool
        public let color: Int
    }

    public let target: String
    public let layoutTrack: String?
    public let canReference: Bool?
    public let status: String
    public let pads: [Pad]
    public let scene: Int?
    public let record: String?
    public let generation: Int?

    public var hasRack: Bool {
        pads.count == 16 && pads.allSatisfy { $0.note < 128 }
    }

    public func notesInHIDOrder() -> [UInt8] {
        (0..<16).map { hasRack ? pads[PadBank.printedIndex($0)].note : PadBank.note($0) }
    }
}
