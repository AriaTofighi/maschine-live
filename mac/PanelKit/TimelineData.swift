import Foundation

private func elapsedBeats(now: UInt64, anchor: UInt64, offset: Double?, tempo: Double, playing: Bool) -> Double {
    guard playing, let offset else { return 0 }
    return max(0, Double(now) - Double(anchor) - offset) / 1e9 * tempo / 60
}

/// A moving playhead read from Live: `beat` at Live's monotonic time `anchorNs`. `length` wraps it (a clip loop).
public struct PlayheadClock: Decodable, Equatable {
    public var beat: Double
    public let tempo: Double
    public let playing: Bool
    public let anchorNs: UInt64
    public let length: Double?

    public init(beat: Double, tempo: Double, playing: Bool, anchorNs: UInt64, length: Double? = nil) {
        self.beat = beat; self.tempo = tempo; self.playing = playing; self.anchorNs = anchorNs; self.length = length
    }

    public func position(at now: UInt64, offset: Double?) -> Double {
        let position = beat + elapsedBeats(now: now, anchor: anchorNs, offset: offset, tempo: tempo, playing: playing)
        guard let length, length > 0 else { return position }
        let wrapped = position.truncatingRemainder(dividingBy: length)
        return wrapped < 0 ? wrapped + length : wrapped
    }
}

/// Keeps a moving playhead continuous across Live's readings. Each reading lands a few milliseconds early or late,
/// so taking it as-is makes the playhead hop back and forth several times a second. A reading close to where
/// the last one predicts only nudges the playhead toward it; a jump (relocate, loop wrap, tempo change) is taken as-is.
public struct PlayheadSmoother {
    private var raw: (beat: Double, anchor: UInt64)?
    private var smoothed: (beat: Double, anchor: UInt64, tempo: Double, key: Int?)?
    static let tolerance = 0.5   // beats
    static let correction = 0.15

    public init() {}

    public mutating func reset() {
        raw = nil
        smoothed = nil
    }

    public mutating func beat(_ beat: Double, anchorNs: UInt64, tempo: Double, playing: Bool,
                              wrap: Double? = nil, loopStart: Double? = nil, key: Int? = nil) -> Double {
        guard playing, tempo > 0, beat.isFinite else {
            reset()
            return beat
        }
        if let raw, let smoothed, raw.anchor == anchorNs, raw.beat == beat, smoothed.key == key {
            return smoothed.beat
        }
        var out = beat
        if let s = smoothed, s.tempo == tempo, s.key == key, anchorNs > s.anchor {
            let predicted = s.beat + Double(anchorNs - s.anchor) / 1e9 * tempo / 60
            var error = beat - predicted
            if let wrap, wrap > 0 { error = Foundation.remainder(error, wrap) }
            if abs(error) < Self.tolerance {
                out = beat - error * (1 - Self.correction)
                if let wrap, wrap > 0 {
                    if let loopStart {
                        if beat >= loopStart && beat < loopStart + wrap {
                            let offset = (out - loopStart).truncatingRemainder(dividingBy: wrap)
                            out = loopStart + (offset < 0 ? offset + wrap : offset)
                        }
                    } else {
                        let offset = out.truncatingRemainder(dividingBy: wrap)
                        out = offset < 0 ? offset + wrap : offset
                    }
                }
            }
        }
        raw = (beat, anchorNs)
        smoothed = (out, anchorNs, tempo, key)
        return out
    }
}

public struct ClipViewData: Decodable, Equatable {
    public struct Lane: Decodable, Equatable {
        public let pitch, color: Int
        public let name: String
    }
    public let name: String
    public let color, minPitch, maxPitch: Int
    public let isDrum, playing, recording, overdub: Bool
    public let tempo, bar, loopStart, loopEnd: Double
    public var beat: Double
    public let anchorNs: UInt64
    public let lanes: [Lane]
    public let notes: [[Double]]
    public let isAudio: Bool?
    public let filePath: String?
    public let gainText: String?
    public let pitchCoarse: Int?
    public let warping: Bool?
    public let looping: Bool?
    public let muted: Bool?
    public var waveform: Waveform? = nil

    public var audio: Bool { isAudio == true }

    private enum CodingKeys: String, CodingKey {
        case name, color, minPitch, maxPitch, isDrum, playing, recording, overdub
        case tempo, beat, bar, loopStart, loopEnd, anchorNs, lanes, notes
        case isAudio, filePath, gainText, pitchCoarse, warping, looping, muted
    }

    public func playheadBeat(at now: UInt64, clockOffset: Double?) -> Double? {
        let length = loopEnd - loopStart
        let position = beat + elapsedBeats(now: now, anchor: anchorNs, offset: clockOffset, tempo: tempo, playing: playing)
        guard length > 0, length.isFinite, position.isFinite else { return nil }
        if looping == false {
            return max(0, min(length, position))
        }
        let wrapped = position.truncatingRemainder(dividingBy: length)
        return wrapped < 0 ? wrapped + length : wrapped
    }

    public func column(at beat: Double?) -> Int? {
        guard let beat, beat.isFinite, loopEnd > loopStart, bar > 0 else { return nil }
        let ratio = max(0, min(0.999999, beat / (loopEnd - loopStart)))
        return audio ? 20 + Int(440 * ratio) : 54 + Int(420 * ratio)
    }

    var showsRecording: Bool { recording || overdub }

    func rendersContent(as other: ClipViewData?) -> Bool {
        guard let other else { return false }
        return name == other.name && color == other.color && minPitch == other.minPitch && maxPitch == other.maxPitch &&
            isDrum == other.isDrum && audio == other.audio && playing == other.playing &&
            showsRecording == other.showsRecording && bar == other.bar &&
            loopEnd - loopStart == other.loopEnd - other.loopStart &&
            filePath == other.filePath && gainText == other.gainText &&
            pitchCoarse == other.pitchCoarse && warping == other.warping &&
            looping == other.looping && muted == other.muted && waveform == other.waveform &&
            lanes == other.lanes && notes == other.notes
    }
}

public struct ArrangeData: Decodable, Equatable {
    public struct Clip: Decodable, Equatable {
        public let start, end, loopLen: Double
        public let name: String
        public let color, midi: Int
        public let muted, targeted: Bool
        public init(from decoder: Decoder) throws {
            var values = try decoder.unkeyedContainer()
            start = try values.decode(Double.self)
            end = try values.decode(Double.self)
            name = try values.decode(String.self)
            color = try values.decode(Int.self)
            midi = try values.decode(Int.self)
            muted = try values.decodeIfPresent(Bool.self) ?? false
            targeted = try values.decodeIfPresent(Bool.self) ?? false
            loopLen = try values.decodeIfPresent(Double.self) ?? 0
        }
    }
    public struct Cue: Decodable, Equatable {
        public let time: Double
        public let name: String
        public init(time: Double, name: String) { self.time = time; self.name = name }
        public init(from decoder: Decoder) throws {
            var values = try decoder.unkeyedContainer()
            time = try values.decode(Double.self)
            name = try values.decode(String.self)
        }
    }
    public struct KnobInfo: Decodable, Equatable {
        public let label: String
        public let value: String
        public init(label: String, value: String) { self.label = label; self.value = value }
        public init(from decoder: Decoder) throws {
            var values = try decoder.unkeyedContainer()
            label = try values.decode(String.self)
            value = try values.decode(String.self)
        }
    }
    public struct Track: Decodable, Equatable {
        public let name: String
        public let color: Int
        public let selected, mute, solo, arm: Bool
        public let group: String?
        public let clips: [Clip]
    }
    public let viewStart, bar, loopStart, loopLength, tempo: Double
    public var beat: Double
    public let viewBars, trackOffset, totalTracks: Int
    public let dense, wide, loopOn, playing, recording: Bool
    /// Track rows on screen: 4, 6 or 8. Older scripts send only `dense` (6 rows).
    public let rows: Int?
    public let anchorNs: UInt64
    public let tracks: [Track]
    public let targetLabel: String?
    /// The target clip's range, sent even when it is scrolled out of view: clip.mute and clip.move name it.
    public let targetStart: Double?
    public let targetEnd: Double?
    public let cues: [Cue]?
    public let knobs: [KnobInfo]?

    public var rowCount: Int { min(8, max(4, rows ?? (dense ? 6 : 4))) }

    // Treat both screens as a single canvas with one track header at its left edge.
    var width: Double { wide ? 872 : 392 }
    func x(_ beat: Double) -> Double {
        84 + (beat - viewStart) / (Double(viewBars) * bar * (wide ? 2 : 1)) * width
    }

    public func playheadPosition(at now: UInt64, offset: Double?) -> Double? {
        guard (1...32).contains(viewBars), bar > 0 else { return nil }
        var position = beat + elapsedBeats(now: now, anchor: anchorNs, offset: offset, tempo: tempo, playing: playing)
        if playing && loopOn && loopLength > 0 && beat < loopStart + loopLength && position >= loopStart + loopLength {
            position = loopStart + (position-loopStart).truncatingRemainder(dividingBy: loopLength)
        }
        return position
    }

    public func playheadBarBeat(at now: UInt64, offset: Double?) -> String? {
        guard let position = playheadPosition(at: now, offset: offset), position.isFinite, bar > 0 else { return nil }
        let pos = max(0, position)
        let barNum = Int(floor(pos / bar)) + 1
        let beatNum = Int(floor(pos.truncatingRemainder(dividingBy: bar))) + 1
        return "\(barNum).\(beatNum)"
    }

    public func column(at now: UInt64, offset: Double?) -> Int? {
        guard let position = playheadPosition(at: now, offset: offset) else { return nil }
        let col = x(position)
        return col >= 84 && col < 84 + width ? Int(col) : nil
    }

    func rendersContent(as other: ArrangeData?, includeKnobs: Bool = false) -> Bool {
        guard let other else { return false }
        return viewStart == other.viewStart && viewBars == other.viewBars && bar == other.bar &&
            loopOn == other.loopOn && loopStart == other.loopStart && loopLength == other.loopLength &&
            rowCount == other.rowCount && wide == other.wide && playing == other.playing &&
            recording == other.recording && targetLabel == other.targetLabel &&
            targetStart == other.targetStart && targetEnd == other.targetEnd &&
            cues == other.cues && (!includeKnobs || knobs == other.knobs) && tracks == other.tracks
    }
}
