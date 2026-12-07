public enum PadShortcut: Int, CaseIterable, Sendable {
    case undo, redo, stepUndo, stepRedo, quantize, quantize50, nudgeLeft, nudgeRight
    case clear, clearAuto, copy, paste, semitoneDown, semitoneUp, octaveDown, octaveUp

    public static func forHIDPad(_ pad: Int) -> PadShortcut? {
        guard (0..<16).contains(pad) else { return nil }
        return Self(rawValue: PadBank.printedIndex(pad))
    }

    public var shortLabel: String {
        ["UNDO", "REDO", "STEP UNDO", "STEP REDO", "QUANTIZE", "QUANT 50%", "NUDGE <", "NUDGE >",
         "CLEAR", "CLR AUTO", "COPY", "PASTE", "SEMI −", "SEMI +", "OCT −", "OCT +"][rawValue]
    }

    public var title: String {
        ["Undo", "Redo", "Step Undo", "Step Redo", "Quantize", "Quantize 50%", "Nudge Left", "Nudge Right",
         "Clear", "Clear Auto", "Copy", "Paste", "Semitone −", "Semitone +", "Octave −", "Octave +"][rawValue]
    }
}

public enum PadEvent: Equatable {
    case midi([UInt8])
    case shortcut(PadShortcut)
    public static let undo = Self.shortcut(.undo)
    public static let redo = Self.shortcut(.redo)
}

/// Pressure hysteresis is independent for each pad. Each press owns its original MIDI note(s)
/// (single note for Drum/Keys, or multi-note chord for Chords mode), reference-counted across pads.
public struct PadBank {
    public private(set) var press: Int
    public private(set) var release: Int
    private var perPadPress: [Int]?
    private var perPadRelease: [Int]?
    public private(set) var notes = (0..<16).map(PadBank.note)
    public private(set) var chords: [[UInt8]]?
    private var sounding = [Int: [UInt8]]()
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

    public func soundingPitches(for pad: Int) -> [UInt8] { sounding[pad] ?? [] }

    public var activePitches: [UInt8] {
        Array(Set(sounding.values.flatMap { $0 })).sorted()
    }

    public mutating func suppressUntilRelease(_ pads: [Int]) { consumed.formUnion(pads) }

    public mutating func setNotes(_ next: [UInt8], chords nextChords: [[UInt8]]? = nil) {
        precondition(next.count == 16 && next.allSatisfy { $0 <= 128 })
        notes = next
        chords = nextChords?.count == 16 ? nextChords : nil
    }

    private func isPitchHeldElsewhere(_ pitch: UInt8) -> Bool {
        sounding.values.contains { $0.contains(pitch) }
    }

    public mutating func inputAll(_ pad: Int, pressure: Int, shift: Bool, velocity: UInt8 = 100,
                                  onsetOverride: Bool = false) -> [PadEvent] {
        guard notes.indices.contains(pad), (0...4095).contains(pressure) else { return [] }
        let releaseLimit = releaseThreshold(for: pad)
        if !onsetOverride && pressure <= releaseLimit {
            consumed.remove(pad)
            lastAftertouch.removeValue(forKey: pad)
            guard let pitches = sounding.removeValue(forKey: pad) else { return [] }
            return pitches.compactMap { pitch in
                isPitchHeldElsewhere(pitch) ? nil : .midi([0x80, pitch, 0])
            }
        }
        let pressLimit = pressThreshold(for: pad)
        guard (onsetOverride || pressure >= pressLimit), sounding[pad] == nil, !consumed.contains(pad) else { return [] }
        if shift, let shortcut = PadShortcut.forHIDPad(pad) {
            consumed.insert(pad)
            return [.shortcut(shortcut)]
        }
        let targetPitches: [UInt8]
        if let chords, !chords[pad].isEmpty {
            targetPitches = chords[pad].filter { $0 < 128 }
        } else {
            let pitch = notes[pad]
            targetPitches = pitch < 128 ? [pitch] : []
        }
        guard !targetPitches.isEmpty else { consumed.insert(pad); return [] }
        let vel = max(1, min(127, velocity))
        var events = [PadEvent]()
        for pitch in targetPitches {
            if !isPitchHeldElsewhere(pitch) {
                events.append(.midi([0x90, pitch, vel]))
            }
        }
        sounding[pad] = targetPitches
        return events
    }

    /// Single-event wrapper preserving compatibility with single-note callers and tests.
    public mutating func input(_ pad: Int, pressure: Int, shift: Bool, velocity: UInt8 = 100,
                               onsetOverride: Bool = false) -> PadEvent? {
        inputAll(pad, pressure: pressure, shift: shift, velocity: velocity, onsetOverride: onsetOverride).first
    }

    /// Emits Polyphonic Key Pressure (`0xA0`) for a sounding pad when its 7-bit pressure changes.
    public mutating func aftertouchAll(_ pad: Int, value: UInt8) -> [[UInt8]] {
        guard let pitches = sounding[pad], !pitches.isEmpty else { return [] }
        let clamped = min(127, value)
        guard lastAftertouch[pad] != clamped else { return [] }
        lastAftertouch[pad] = clamped
        return pitches.map { [0xA0, $0, clamped] }
    }

    public mutating func aftertouch(_ pad: Int, value: UInt8) -> [UInt8]? {
        aftertouchAll(pad, value: value).first
    }

    public mutating func sample(_ pad: Int, pressure: Int) -> [UInt8]? {
        guard case let .midi(message) = input(pad, pressure: pressure, shift: false) else { return nil }
        return message
    }

    public mutating func releaseAll(waitForRelease: Bool = false) -> [[UInt8]] {
        let pitches = Set(sounding.values.flatMap { $0 })
        if waitForRelease { consumed.formUnion(sounding.keys) } else { consumed.removeAll() }
        sounding.removeAll()
        lastAftertouch.removeAll()
        return pitches.sorted().map { [0x80, $0, 0] }
    }
}
