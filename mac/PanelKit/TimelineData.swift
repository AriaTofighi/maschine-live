import Foundation

private func elapsedBeats(now: UInt64, anchor: UInt64, offset: Double?, tempo: Double, playing: Bool) -> Double {
    guard playing, let offset else { return 0 }
    return max(0, Double(now) - Double(anchor) - offset) / 1e9 * tempo / 60
}

public struct ClipViewData: Decodable, Equatable {
    public struct Lane: Decodable, Equatable {
        public let pitch, color: Int
        public let name: String
    }
    public let name: String
    public let color, minPitch, maxPitch: Int
    public let isDrum, playing, recording, overdub: Bool
    public let tempo, beat, bar, loopStart, loopEnd: Double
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
    /// No clip yet: the view shows where a recording would go ("Ready to record").
    public let empty: Bool?
    public var waveform: Waveform? = nil

    public var audio: Bool { isAudio == true }

    private enum CodingKeys: String, CodingKey {
        case name, color, minPitch, maxPitch, isDrum, playing, recording, overdub
        case tempo, beat, bar, loopStart, loopEnd, anchorNs, lanes, notes
        case isAudio, filePath, gainText, pitchCoarse, warping, looping, muted, empty
    }

    public func playheadBeat(at now: UInt64, clockOffset: Double?) -> Double? {
        let length = loopEnd - loopStart
        let position = beat + elapsedBeats(now: now, anchor: anchorNs, offset: clockOffset, tempo: tempo, playing: playing)
        guard length > 0, length.isFinite, position.isFinite else { return nil }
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
            looping == other.looping && muted == other.muted && empty == other.empty && waveform == other.waveform &&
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
    public let viewStart, bar, loopStart, loopLength, beat, tempo: Double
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

    public func column(at now: UInt64, offset: Double?) -> Int? {
        guard (1...32).contains(viewBars), bar > 0 else { return nil }
        var position = beat + elapsedBeats(now: now, anchor: anchorNs, offset: offset, tempo: tempo, playing: playing)
        if playing && loopOn && loopLength > 0 && beat < loopStart + loopLength && position >= loopStart + loopLength {
            position = loopStart + (position-loopStart).truncatingRemainder(dividingBy: loopLength)
        }
        let col = x(position)
        return col >= 84 && col < 84 + width ? Int(col) : nil
    }

    func rendersContent(as other: ArrangeData?) -> Bool {
        guard let other else { return false }
        return viewStart == other.viewStart && viewBars == other.viewBars && bar == other.bar &&
            loopOn == other.loopOn && loopStart == other.loopStart && loopLength == other.loopLength &&
            rowCount == other.rowCount && wide == other.wide && playing == other.playing &&
            recording == other.recording && targetLabel == other.targetLabel &&
            targetStart == other.targetStart && targetEnd == other.targetEnd &&
            cues == other.cues && knobs == other.knobs && tracks == other.tracks
    }
}
