import Foundation
import PadKit
import PanelKit

public struct TrackStrip: Decodable, Equatable {
    public let name: String
    public let color: Int
    public let selected: Bool
    public let mute: Bool
    public let solo: Bool
    public let arm: Bool
    public let canArm: Bool
    public let isMidi: Bool
}

/// Loop recording and quantize settings, chosen with PATTERN and EVENTS.
public struct LoopSettings: Decodable, Equatable {
    public var bars: Int
    public var overdub: Bool
    public var grid: Int
    public var triplet: Bool
    public var strength: Int
    public var gridLabel: String
    public var recordQuantize: Bool
    public var loopStart: Double?
    public var loopLength: Double?
    public var bar: Double?

    public init(bars: Int = 2, overdub: Bool = true, grid: Int = 2, triplet: Bool = false, strength: Int = 100,
                gridLabel: String = "1/16", recordQuantize: Bool = false,
                loopStart: Double? = nil, loopLength: Double? = nil, bar: Double? = nil) {
        self.bars = bars
        self.overdub = overdub
        self.grid = grid
        self.triplet = triplet
        self.strength = strength
        self.gridLabel = gridLabel
        self.recordQuantize = recordQuantize
        self.loopStart = loopStart
        self.loopLength = loopLength
        self.bar = bar
    }

    public var startBar: Int {
        let b = max(1.0, bar ?? 4.0)
        return Int(floor((loopStart ?? 0.0) / b)) + 1
    }

    public var lengthBars: Double {
        let b = max(1.0, bar ?? 4.0)
        return max(0.0, (loopLength ?? Double(bars) * b) / b)
    }

    public var endBar: Int {
        let b = max(1.0, bar ?? 4.0)
        let start = loopStart ?? 0.0
        let len = loopLength ?? Double(bars) * b
        return Int(floor((start + max(0.0, len - 0.001)) / b)) + 1
    }
}

/// A take recording where the pads play. Positions are in beats.
public struct Take: Decodable, Equatable {
    public let state: String
    public let pos: Double
    public let length: Double
    /// Beats per bar in the Set's time signature.
    public let bar: Double

    /// "REC · bar 2 / 4", "Overdub · bar 1 / 2" or "REC · waiting".
    public var label: String {
        if state == "waiting" { return "REC · waiting" }
        let name = state == "overdub" ? "Overdub" : "REC"
        let beats = max(1, bar)
        let current = Int(pos / beats) + 1
        guard length > 0 else { return "\(name) · bar \(current)" }
        let total = max(1, Int((length / beats).rounded()))
        return "\(name) · bar \(min(current, total)) / \(total)"
    }
}

/// Live's song position at a moment on the Remote Script's monotonic clock.
public struct SongClock: Decodable, Equatable {
    public let ns: UInt64
    public let beat: Double
    public let tempo: Double
    public let running: Bool
}

/// Asynchronous completion notice from a deferred browser load.
public struct LoadNotice: Decodable, Equatable {
    public let id: Int
    public let text: String
}

/// State fields shared by full snapshots and partial revisions.
public struct LiveState: Decodable {
    public var selected: String?
    public var playing: Bool?
    public var tempo: Double?
    public var generation: Int?
    public var volume: String?
    public var timing: String?
    public var scriptVersion: String?
    public var drums: DrumLayout?
    public var page: ControlPage?
    public var padMode: String?
    public var tracks: [TrackStrip]?
    public var selectedColor: Int?
    public var metronome: Bool?
    public var autoArm: Bool?
    public var sessionRecord: Bool?
    public var looping: Bool?
    public var deviceLocked: Bool?
    public var follow: Bool?
    /// Live shows Arrangement View: REC, PATTERN, EVENTS and DUPLICATE work on the timeline.
    public var arranger: Bool?
    public var canMakePlayable: Bool?
    public var looper: LoopSettings?
    /// The 8 knobs on Drum, Keys and Chords: the sound the pads play.
    public var clipView: ClipViewData?
    public var sound: ControlPage?
    public var take: Take?
    public var padNotes: [Int]?
    public var padChords: [[Int]]?
    public var clock: SongClock?
    public var loadNotice: LoadNotice?

    mutating func apply(_ patch: Self, drumsChanged: Bool, pageChanged: Bool,
                        padNotesChanged: Bool = false, padChordsChanged: Bool = false, takeChanged: Bool = false,
                        soundChanged: Bool = false, clipViewChanged: Bool = false) {
        if let value = patch.selected { selected = value }
        if let value = patch.playing { playing = value }
        if let value = patch.tempo { tempo = value }
        if let value = patch.generation { generation = value }
        if let value = patch.volume { volume = value }
        if let value = patch.timing { timing = value }
        if let value = patch.scriptVersion { scriptVersion = value }
        if drumsChanged { drums = patch.drums }
        if pageChanged { page = patch.page }
        if let value = patch.padMode { padMode = value }
        if let value = patch.tracks { tracks = value }
        if let value = patch.selectedColor { selectedColor = value }
        if let value = patch.metronome { metronome = value }
        if let value = patch.autoArm { autoArm = value }
        if let value = patch.sessionRecord { sessionRecord = value }
        if let value = patch.looping { looping = value }
        if let value = patch.deviceLocked { deviceLocked = value }
        if let value = patch.follow { follow = value }
        if let value = patch.arranger { arranger = value }
        if let value = patch.canMakePlayable { canMakePlayable = value }
        if let value = patch.looper { looper = value }
        if takeChanged { take = patch.take }
        if clipViewChanged { clipView = patch.clipView }
        if soundChanged { sound = patch.sound }
        if let value = patch.clock { clock = value }
        if let value = patch.loadNotice { loadNotice = value }
        if padNotesChanged { padNotes = patch.padNotes }
        if padChordsChanged { padChords = patch.padChords }
    }
}

struct WireMessage: Decodable {
    let v: Int
    let kind: String
    let session, nonce, proof: String?
    let start, ns, arrivedNs, applyNs, finishNs: UInt64?
    let generation, revision, base, id, depth: Int?
    let ok, retry: Bool?
    let message: String?
    let levels: [Int]?
    let fields: LiveState?
    let drumsChanged, pageChanged, padNotesChanged, padChordsChanged, takeChanged, clipViewChanged, soundChanged: Bool

    private enum Keys: String, CodingKey {
        case v, kind, session, nonce, proof, start, ns, arrivedNs, applyNs, finishNs
        case generation, revision, base, id, depth, ok, retry, message, levels, drums, page, changes, padNotes, padChords, take, sound, clipView
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        v = try c.decode(Int.self, forKey: .v)
        kind = try c.decode(String.self, forKey: .kind)
        session = try c.decodeIfPresent(String.self, forKey: .session)
        nonce = try c.decodeIfPresent(String.self, forKey: .nonce)
        proof = try c.decodeIfPresent(String.self, forKey: .proof)
        start = try c.decodeIfPresent(UInt64.self, forKey: .start)
        ns = try c.decodeIfPresent(UInt64.self, forKey: .ns)
        arrivedNs = try c.decodeIfPresent(UInt64.self, forKey: .arrivedNs)
        applyNs = try c.decodeIfPresent(UInt64.self, forKey: .applyNs)
        finishNs = try c.decodeIfPresent(UInt64.self, forKey: .finishNs)
        generation = try c.decodeIfPresent(Int.self, forKey: .generation)
        revision = try c.decodeIfPresent(Int.self, forKey: .revision)
        base = try c.decodeIfPresent(Int.self, forKey: .base)
        id = try c.decodeIfPresent(Int.self, forKey: .id)
        depth = try c.decodeIfPresent(Int.self, forKey: .depth)
        ok = try c.decodeIfPresent(Bool.self, forKey: .ok)
        retry = try c.decodeIfPresent(Bool.self, forKey: .retry)
        message = try c.decodeIfPresent(String.self, forKey: .message)
        levels = try c.decodeIfPresent([Int].self, forKey: .levels)
        if kind == "snapshot" {
            fields = try LiveState(from: decoder)
            drumsChanged = true
            pageChanged = true
            padNotesChanged = true
            padChordsChanged = true
            takeChanged = true
            clipViewChanged = true
            soundChanged = true
        } else if kind == "delta", c.contains(.changes), !(try c.decodeNil(forKey: .changes)) {
            let patch = try c.superDecoder(forKey: .changes)
            fields = try LiveState(from: patch)
            let keys = try patch.container(keyedBy: Keys.self)
            drumsChanged = keys.contains(.drums)
            pageChanged = keys.contains(.page)
            padNotesChanged = keys.contains(.padNotes)
            padChordsChanged = keys.contains(.padChords)
            takeChanged = keys.contains(.take)
            clipViewChanged = keys.contains(.clipView)
            soundChanged = keys.contains(.sound)
        } else {
            fields = nil
            drumsChanged = false
            pageChanged = false
            padNotesChanged = false
            padChordsChanged = false
            takeChanged = false
            clipViewChanged = false
            soundChanged = false
        }
    }
}
