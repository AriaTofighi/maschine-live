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
    public var playhead: Double?
    public var punchIn: Bool?
    public var punchOut: Bool?

    public init(bars: Int = 2, overdub: Bool = true, grid: Int = 2, triplet: Bool = false, strength: Int = 100,
                gridLabel: String = "1/16", recordQuantize: Bool = false,
                loopStart: Double? = nil, loopLength: Double? = nil, bar: Double? = nil,
                playhead: Double? = nil, punchIn: Bool? = nil, punchOut: Bool? = nil) {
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
        self.playhead = playhead
        self.punchIn = punchIn
        self.punchOut = punchOut
    }

    public var playheadBarBeat: String {
        let b = max(1.0, bar ?? 4.0)
        let pos = max(0.0, playhead ?? 0.0)
        let barNum = Int(floor(pos / b)) + 1
        let beatNum = Int(floor(pos.truncatingRemainder(dividingBy: b))) + 1
        return "\(barNum).\(beatNum)"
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

    public var anchorNs: UInt64? = nil
    public var numerator: Int? = nil
    /// Count-in only: false when the take will be a Session clip, whose song position means nothing.
    public var arranger: Bool? = nil

    /// "REC · bar 2 / 4", "Overdub · bar 1 / 2" or "REC · waiting".
    public var label: String {
        if state == "count-in" { return "Count-in" }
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

/// The Pigments instance the Device page (scope "device") or the pads' sound (scope "sound") is on.
/// `id` is the 12-hex state id in the Rack chain name; nil for a Pigments the MK3 did not build.
public struct PigmentsDevice: Decodable, Equatable {
    public var id: String?
    public var chain: String
    public var rack: String
    public var track: String
    public var locked: Bool
    public var nested: Bool
    /// Parameters including Device On, so the window holds `count - 1`.
    public var count: Int
    /// Parameter names from index 1 (at most 128).
    public var names: [String]
    public var layout: String?
    public var automated: Bool
    public var scope: String
    /// Where the Pigments' top-level device sits on its track (-1 unknown): tells two copies of one preset apart.
    public var position: Int

    public init(id: String? = nil, chain: String = "", rack: String = "", track: String = "", locked: Bool = false,
                nested: Bool = false, count: Int = 0, names: [String] = [], automated: Bool = false, scope: String = "device",
                position: Int = -1) {
        self.id = id
        self.chain = chain
        self.rack = rack
        self.track = track
        self.locked = locked
        self.nested = nested
        self.count = count
        self.names = names
        self.automated = automated
        self.scope = scope
        self.position = position
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id)
        chain = try c.decodeIfPresent(String.self, forKey: .chain) ?? ""
        rack = try c.decodeIfPresent(String.self, forKey: .rack) ?? ""
        track = try c.decodeIfPresent(String.self, forKey: .track) ?? ""
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        nested = try c.decodeIfPresent(Bool.self, forKey: .nested) ?? false
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 0
        names = try c.decodeIfPresent([String].self, forKey: .names) ?? []
        layout = try c.decodeIfPresent(String.self, forKey: .layout)
        automated = try c.decodeIfPresent(Bool.self, forKey: .automated) ?? false
        scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? "device"
        position = try c.decodeIfPresent(Int.self, forKey: .position) ?? -1
    }

    private enum CodingKeys: String, CodingKey { case id, chain, rack, track, locked, nested, count, names, layout, automated, scope, position }
}

/// One answer to `pigments.read`: normalised values of `count` parameters from `start`.
public struct PigmentsReadResult: Decodable, Equatable {
    public var token: Int
    public var start: Int
    public var values: [Double]

    public init(token: Int, start: Int, values: [Double]) {
        self.token = token
        self.start = start
        self.values = values
    }
}

/// Where a `pigments.rebuild` stands: "pending", "done" or "failed".
public struct PigmentsRebuildStatus: Decodable, Equatable {
    public var token: Int
    public var status: String
    public var message: String

    public init(token: Int, status: String, message: String = "") {
        self.token = token
        self.status = status
        self.message = message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        token = try c.decode(Int.self, forKey: .token)
        status = try c.decode(String.self, forKey: .status)
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
    }

    private enum CodingKeys: String, CodingKey { case token, status, message }
}

/// The native Live synth (Wavetable, Drift, …) the Device page or the pads' sound is on. `id` is session-local:
/// it stays the same while the device lives and is never handed to another device.
public struct NativeSynthDevice: Decodable, Equatable {
    public var id: Int
    public var cls: String
    public var kind: String
    public var name: String
    public var track: String
    public var rack: String
    public var chain: String
    public var position: Int
    /// Parameters including Device On.
    public var count: Int
    public var layout: String
    /// Every parameter name from index 0, untruncated; empty once the host acknowledged `layout`.
    public var names: [String]
    public var scope: String
    public var nested: Bool
    public var locked: Bool
    /// Indices Live won't let a script move (a Rack Macro or Session automation drives them).
    public var disabled: [Int]
    /// LOM properties: name -> value.
    public var props: [String: Double]
    /// Simpler's sample name, nil without one or on other synths.
    public var sample: String?
    public var actions: [String]

    public init(id: Int, cls: String, kind: String = "", name: String = "", track: String = "", rack: String = "",
                chain: String = "", position: Int = -1, count: Int = 0, layout: String = "", names: [String] = [],
                scope: String = "device", nested: Bool = false, locked: Bool = false, disabled: [Int] = [],
                props: [String: Double] = [:], sample: String? = nil, actions: [String] = []) {
        self.id = id
        self.cls = cls
        self.kind = kind
        self.name = name
        self.track = track
        self.rack = rack
        self.chain = chain
        self.position = position
        self.count = count
        self.layout = layout
        self.names = names
        self.scope = scope
        self.nested = nested
        self.locked = locked
        self.disabled = disabled
        self.props = props
        self.sample = sample
        self.actions = actions
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(Int.self, forKey: .id)
        cls = try c.decode(String.self, forKey: .cls)
        kind = try c.decodeIfPresent(String.self, forKey: .kind) ?? cls
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        track = try c.decodeIfPresent(String.self, forKey: .track) ?? ""
        rack = try c.decodeIfPresent(String.self, forKey: .rack) ?? ""
        chain = try c.decodeIfPresent(String.self, forKey: .chain) ?? ""
        position = try c.decodeIfPresent(Int.self, forKey: .position) ?? -1
        count = try c.decodeIfPresent(Int.self, forKey: .count) ?? 0
        layout = try c.decodeIfPresent(String.self, forKey: .layout) ?? ""
        names = try c.decodeIfPresent([String].self, forKey: .names) ?? []
        scope = try c.decodeIfPresent(String.self, forKey: .scope) ?? "device"
        nested = try c.decodeIfPresent(Bool.self, forKey: .nested) ?? false
        locked = try c.decodeIfPresent(Bool.self, forKey: .locked) ?? false
        disabled = try c.decodeIfPresent([Int].self, forKey: .disabled) ?? []
        props = try c.decodeIfPresent([String: Double].self, forKey: .props) ?? [:]
        sample = try c.decodeIfPresent(String.self, forKey: .sample)
        actions = try c.decodeIfPresent([String].self, forKey: .actions) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case id, cls, kind, name, track, rack, chain, position, count, layout, names, scope, nested, locked, disabled, props, sample, actions
    }
}

/// Values of the parameters the host watches: `[index, norm, text]`.
public struct SynthValues: Decodable, Equatable {
    public var id: Int
    public var values: [Watched]

    public struct Watched: Decodable, Equatable {
        public var index: Int
        public var norm: Double
        public var text: String

        public init(index: Int, norm: Double, text: String) {
            self.index = index
            self.norm = norm
            self.text = text
        }

        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            index = try c.decode(Int.self)
            norm = try c.decode(Double.self)
            text = try c.decode(String.self)
        }
    }

    public init(id: Int, values: [Watched]) {
        self.id = id
        self.values = values
    }
}

/// Choices of the synth's properties and watched quantized parameters (`p<index>`), from Live.
public struct SynthOptions: Decodable, Equatable {
    public var id: Int
    public var options: [String: [String]]

    public init(id: Int, options: [String: [String]]) {
        self.id = id
        self.options = options
    }
}

/// Wavetable's modulation matrix: per routed target, its non-zero amounts (−1…1) by source index.
public struct SynthMatrix: Decodable, Equatable {
    public var id: Int
    public var sources: [String]
    public var rows: [Row]

    public struct Row: Decodable, Equatable {
        public var target: String
        public var amounts: [Int: Double]

        public init(target: String, amounts: [Int: Double]) {
            self.target = target
            self.amounts = amounts
        }

        public init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            target = try c.decode(String.self)
            var amounts: [Int: Double] = [:]
            for pair in try c.decode([[Double]].self) where pair.count == 2 { amounts[Int(pair[0])] = pair[1] }
            self.amounts = amounts
        }
    }

    public init(id: Int, sources: [String], rows: [Row]) {
        self.id = id
        self.sources = sources
        self.rows = rows
    }
}

/// One answer to `synth.read`: normalised and raw values of parameters from `start`.
public struct SynthReadResult: Decodable, Equatable {
    public var token: Int
    public var start: Int
    public var id: Int
    public var values: [Double]
    public var raw: [Double]
    public var quantized: [Int]
    public var total: Int

    public init(token: Int, start: Int, id: Int, values: [Double], raw: [Double] = [], quantized: [Int] = [], total: Int = 0) {
        self.token = token
        self.start = start
        self.id = id
        self.values = values
        self.raw = raw.isEmpty ? values : raw
        self.quantized = quantized
        self.total = total
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        token = try c.decode(Int.self, forKey: .token)
        start = try c.decode(Int.self, forKey: .start)
        id = try c.decodeIfPresent(Int.self, forKey: .id) ?? 0
        values = try c.decode([Double].self, forKey: .values)
        raw = try c.decodeIfPresent([Double].self, forKey: .raw) ?? values
        quantized = try c.decodeIfPresent([Int].self, forKey: .quantized) ?? []
        total = try c.decodeIfPresent(Int.self, forKey: .total) ?? 0
    }

    private enum CodingKeys: String, CodingKey { case token, start, id, values, raw, quantized, total }
}

/// Where a `synth.insert` stands: "pending", "done" (with the new device's id) or "failed".
public struct SynthLoadStatus: Decodable, Equatable {
    public var token: Int
    public var status: String
    public var message: String
    public var id: Int?

    public init(token: Int, status: String, message: String = "", id: Int? = nil) {
        self.token = token
        self.status = status
        self.message = message
        self.id = id
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        token = try c.decode(Int.self, forKey: .token)
        status = try c.decode(String.self, forKey: .status)
        message = try c.decodeIfPresent(String.self, forKey: .message) ?? ""
        id = try c.decodeIfPresent(Int.self, forKey: .id)
    }

    private enum CodingKeys: String, CodingKey { case token, status, message, id }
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
    public var backToArranger: Bool?
    public var punchIn: Bool?
    public var punchOut: Bool?
    public var canCaptureMidi: Bool?
    public var reEnableAuto: Bool?
    public var canMakePlayable: Bool?
    public var looper: LoopSettings?
    /// The 8 knobs on Drum, Keys and Chords: the sound the pads play.
    public var clipView: ClipViewData?
    public var sound: ControlPage?
    public var take: Take?
    public var padNotes: [Int]?
    public var padChords: [[Int]]?
    /// What the pads play while another page is shown in Keys or Chords: note or chord names, HID order.
    public var padLabels: [String]?
    public var clock: SongClock?
    public var loadNotice: LoadNotice?
    /// Nil when the focused device holds no Pigments. A delta that carries `null` clears it.
    public var pigments: PigmentsDevice?
    public var pigmentsRead: PigmentsReadResult?
    public var pigmentsRebuild: PigmentsRebuildStatus?
    /// Nil when the focus is on no native synth. Each `synth*` field is replaced whole when a delta names it.
    public var synth: NativeSynthDevice?
    public var synthValues: SynthValues?
    public var synthOptions: SynthOptions?
    public var synthMatrix: SynthMatrix?
    public var synthRead: SynthReadResult?
    public var synthLoad: SynthLoadStatus?

    /// The `synth*` keys a message carries.
    public static let synthKeys: Set<String> = ["synth", "synthValues", "synthOptions", "synthMatrix", "synthRead", "synthLoad"]

    mutating func apply(_ patch: Self, drumsChanged: Bool, pageChanged: Bool,
                        padNotesChanged: Bool = false, padChordsChanged: Bool = false, padLabelsChanged: Bool = false,
                        takeChanged: Bool = false,
                        soundChanged: Bool = false, clipViewChanged: Bool = false,
                        pigmentsChanged: Bool = false, pigmentsReadChanged: Bool = false, pigmentsRebuildChanged: Bool = false,
                        synthChanged: Set<String> = []) {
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
        if let value = patch.backToArranger { backToArranger = value }
        if let value = patch.punchIn { punchIn = value }
        if let value = patch.punchOut { punchOut = value }
        if let value = patch.canCaptureMidi { canCaptureMidi = value }
        if let value = patch.reEnableAuto { reEnableAuto = value }
        if let value = patch.canMakePlayable { canMakePlayable = value }
        if let value = patch.looper { looper = value }
        if takeChanged { take = patch.take }
        if clipViewChanged { clipView = patch.clipView }
        if soundChanged { sound = patch.sound }
        if let value = patch.clock { clock = value }
        if let value = patch.loadNotice { loadNotice = value }
        if pigmentsChanged { pigments = patch.pigments }
        if pigmentsReadChanged { pigmentsRead = patch.pigmentsRead }
        if pigmentsRebuildChanged { pigmentsRebuild = patch.pigmentsRebuild }
        if synthChanged.contains("synth") { synth = patch.synth }
        if synthChanged.contains("synthValues") { synthValues = patch.synthValues }
        if synthChanged.contains("synthOptions") { synthOptions = patch.synthOptions }
        if synthChanged.contains("synthMatrix") { synthMatrix = patch.synthMatrix }
        if synthChanged.contains("synthRead") { synthRead = patch.synthRead }
        if synthChanged.contains("synthLoad") { synthLoad = patch.synthLoad }
        if padNotesChanged { padNotes = patch.padNotes }
        if padChordsChanged { padChords = patch.padChords }
        if padLabelsChanged { padLabels = patch.padLabels }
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
    let drumsChanged, pageChanged, padNotesChanged, padChordsChanged, padLabelsChanged, takeChanged, clipViewChanged, soundChanged: Bool
    let pigmentsChanged, pigmentsReadChanged, pigmentsRebuildChanged: Bool
    let synthChanged: Set<String>

    private enum Keys: String, CodingKey {
        case v, kind, session, nonce, proof, start, ns, arrivedNs, applyNs, finishNs
        case generation, revision, base, id, depth, ok, retry, message, levels, drums, page, changes, padNotes, padChords, padLabels, take, sound, clipView
        case pigments, pigmentsRead, pigmentsRebuild
        case synth, synthValues, synthOptions, synthMatrix, synthRead, synthLoad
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
            padLabelsChanged = true
            takeChanged = true
            clipViewChanged = true
            soundChanged = true
            pigmentsChanged = true
            pigmentsReadChanged = true
            pigmentsRebuildChanged = true
            synthChanged = LiveState.synthKeys
        } else if kind == "delta", c.contains(.changes), !(try c.decodeNil(forKey: .changes)) {
            let patch = try c.superDecoder(forKey: .changes)
            fields = try LiveState(from: patch)
            let keys = try patch.container(keyedBy: Keys.self)
            drumsChanged = keys.contains(.drums)
            pageChanged = keys.contains(.page)
            padNotesChanged = keys.contains(.padNotes)
            padChordsChanged = keys.contains(.padChords)
            padLabelsChanged = keys.contains(.padLabels)
            takeChanged = keys.contains(.take)
            clipViewChanged = keys.contains(.clipView)
            soundChanged = keys.contains(.sound)
            pigmentsChanged = keys.contains(.pigments)
            pigmentsReadChanged = keys.contains(.pigmentsRead)
            pigmentsRebuildChanged = keys.contains(.pigmentsRebuild)
            synthChanged = Set(keys.allKeys.map(\.stringValue)).intersection(LiveState.synthKeys)
        } else {
            fields = nil
            drumsChanged = false
            pageChanged = false
            padNotesChanged = false
            padChordsChanged = false
            padLabelsChanged = false
            takeChanged = false
            clipViewChanged = false
            soundChanged = false
            pigmentsChanged = false
            pigmentsReadChanged = false
            pigmentsRebuildChanged = false
            synthChanged = []
        }
    }
}
