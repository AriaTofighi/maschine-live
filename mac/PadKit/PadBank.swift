public enum PadEvent: Equatable {
    case midi([UInt8])
    case undo
    case redo
}

/// Pressure hysteresis is independent for each pad. Each press owns its original MIDI note.
public struct PadBank {
    public let press: Int
    public let release: Int
    public private(set) var notes = (0..<16).map(PadBank.note)
    private var sounding = [Int: UInt8]()
    private var consumed = Set<Int>()
    public var held: Set<Int> { Set(sounding.keys) }

    public init(press: Int = 256, release: Int = 180) {
        precondition((1...4095).contains(press) && (0..<press).contains(release))
        self.press = press
        self.release = release
    }

    public static func printedIndex(_ hid: Int) -> Int {
        precondition((0..<16).contains(hid))
        return 4 * (3 - hid / 4) + hid % 4
    }

    public static func note(_ pad: Int) -> UInt8 { UInt8(36 + printedIndex(pad)) }

    public func isSounding(_ pad: Int) -> Bool { sounding[pad] != nil }

    public func isDown(_ pad: Int) -> Bool { sounding[pad] != nil || consumed.contains(pad) }

    public mutating func suppressUntilRelease(_ pads: [Int]) { consumed.formUnion(pads) }

    public mutating func setNotes(_ next: [UInt8]) {
        precondition(next.count == 16 && next.allSatisfy { $0 <= 128 })
        notes = next
    }

    public mutating func input(_ pad: Int, pressure: Int, shift: Bool, velocity: UInt8 = 100) -> PadEvent? {
        guard notes.indices.contains(pad), (0...4095).contains(pressure) else { return nil }
        if pressure <= release {
            consumed.remove(pad)
            guard let pitch = sounding.removeValue(forKey: pad),
                  !sounding.values.contains(pitch) else { return nil }
            return .midi([0x80, pitch, 0])
        }
        guard pressure >= press, sounding[pad] == nil, !consumed.contains(pad) else { return nil }
        if shift && (pad == 12 || pad == 13) {
            consumed.insert(pad)
            return pad == 12 ? .undo : .redo
        }
        let pitch = notes[pad]
        guard pitch < 128 else { consumed.insert(pad); return nil }
        let alreadyPlaying = sounding.values.contains(pitch)
        sounding[pad] = pitch
        return alreadyPlaying ? nil : .midi([0x90, pitch, max(1, min(127, velocity))])
    }

    public mutating func sample(_ pad: Int, pressure: Int) -> [UInt8]? {
        guard case let .midi(message) = input(pad, pressure: pressure, shift: false) else { return nil }
        return message
    }

    public mutating func releaseAll(waitForRelease: Bool = false) -> [[UInt8]] {
        let pitches = Set(sounding.values)
        if waitForRelease { consumed.formUnion(sounding.keys) } else { consumed.removeAll() }
        sounding.removeAll()
        return pitches.sorted().map { [0x80, $0, 0] }
    }
}
