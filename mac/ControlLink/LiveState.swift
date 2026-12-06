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

/// Live's song position at a moment on the Remote Script's monotonic clock.
public struct SongClock: Decodable, Equatable {
    public let ns: UInt64
    public let beat: Double
    public let tempo: Double
    public let running: Bool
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
    public var padNotes: [Int]?
    public var padChords: [[Int]]?
    public var clock: SongClock?

    mutating func apply(_ patch: Self, drumsChanged: Bool, pageChanged: Bool,
                        padNotesChanged: Bool = false, padChordsChanged: Bool = false) {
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
        if let value = patch.clock { clock = value }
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
    let ok: Bool?
    let levels: [Int]?
    let fields: LiveState?
    let drumsChanged, pageChanged, padNotesChanged, padChordsChanged: Bool

    private enum Keys: String, CodingKey {
        case v, kind, session, nonce, proof, start, ns, arrivedNs, applyNs, finishNs
        case generation, revision, base, id, depth, ok, levels, drums, page, changes, padNotes, padChords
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
        levels = try c.decodeIfPresent([Int].self, forKey: .levels)
        if kind == "snapshot" {
            fields = try LiveState(from: decoder)
            drumsChanged = true
            pageChanged = true
            padNotesChanged = true
            padChordsChanged = true
        } else if kind == "delta", c.contains(.changes), !(try c.decodeNil(forKey: .changes)) {
            let patch = try c.superDecoder(forKey: .changes)
            fields = try LiveState(from: patch)
            let keys = try patch.container(keyedBy: Keys.self)
            drumsChanged = keys.contains(.drums)
            pageChanged = keys.contains(.page)
            padNotesChanged = keys.contains(.padNotes)
            padChordsChanged = keys.contains(.padChords)
        } else {
            fields = nil
            drumsChanged = false
            pageChanged = false
            padNotesChanged = false
            padChordsChanged = false
        }
    }
}
