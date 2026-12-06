public enum PadEvent: Equatable {
    case midi([UInt8])
    case undo
    case redo
}

/// Pressure hysteresis is independent for each pad. Each press owns its original MIDI note.
public struct PadBank {
    public private(set) var press: Int
    public private(set) var release: Int
    private var perPadPress: [Int]?
    private var perPadRelease: [Int]?
    public private(set) var notes = (0..<16).map(PadBank.note)
    private var sounding = [Int: UInt8]()
    private var lastAftertouch = [Int: UInt8]()
    private var consumed = Set<Int>()
    public var held: Set<Int> { Set(sounding.keys) }

    public init(press: Int = 256, release: Int = 180) {
        precondition((1...4095).contains(press) && (0..<press).contains(release))
        self.press = press
        self.release = release
    }

    public mutating func apply(_ response: PadResponse) {
        press = response.sensitivity.press
        release = response.sensitivity.release
        perPadPress = response.calibration?.press
        perPadRelease = response.calibration?.release
    }

    public func pressThreshold(for pad: Int) -> Int {
        if let perPadPress, perPadPress.indices.contains(pad) { return perPadPress[pad] }
        return press
    }

    public func releaseThreshold(for pad: Int) -> Int {
        if let perPadRelease, perPadRelease.indices.contains(pad) { return perPadRelease[pad] }
        return release
    }

    public static func areAdjacent(_ a: Int, _ b: Int) -> Bool {
        guard (0..<16).contains(a), (0..<16).contains(b), a != b else { return false }
        return abs(a / 4 - b / 4) + abs(a % 4 - b % 4) == 1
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

    public mutating func input(_ pad: Int, pressure: Int, shift: Bool, velocity: UInt8 = 100,
                               onsetOverride: Bool = false) -> PadEvent? {
        guard notes.indices.contains(pad), (0...4095).contains(pressure) else { return nil }
        let releaseLimit = releaseThreshold(for: pad)
        if !onsetOverride && pressure <= releaseLimit {
            consumed.remove(pad)
            lastAftertouch.removeValue(forKey: pad)
            guard let pitch = sounding.removeValue(forKey: pad),
                  !sounding.values.contains(pitch) else { return nil }
            return .midi([0x80, pitch, 0])
        }
        let pressLimit = pressThreshold(for: pad)
        guard (onsetOverride || pressure >= pressLimit), sounding[pad] == nil, !consumed.contains(pad) else { return nil }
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

    /// Emits Polyphonic Key Pressure (`0xA0`) for a sounding pad when its 7-bit pressure changes.
    public mutating func aftertouch(_ pad: Int, value: UInt8) -> [UInt8]? {
        guard let pitch = sounding[pad] else { return nil }
        let clamped = min(127, value)
        guard lastAftertouch[pad] != clamped else { return nil }
        lastAftertouch[pad] = clamped
        return [0xA0, pitch, clamped]
    }

    public mutating func sample(_ pad: Int, pressure: Int) -> [UInt8]? {
        guard case let .midi(message) = input(pad, pressure: pressure, shift: false) else { return nil }
        return message
    }

    public mutating func releaseAll(waitForRelease: Bool = false) -> [[UInt8]] {
        let pitches = Set(sounding.values)
        if waitForRelease { consumed.formUnion(sounding.keys) } else { consumed.removeAll() }
        sounding.removeAll()
        lastAftertouch.removeAll()
        return pitches.sorted().map { [0x80, $0, 0] }
    }
}
