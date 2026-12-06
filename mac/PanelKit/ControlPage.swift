import Foundation
import PadKit

/// What the screens show while Note Repeat is held or latched.
public struct NoteRepeatStatus: Equatable {
    /// 0 = 1/4, 1 = 1/8, 2 = 1/16, 3 = 1/32.
    public var division: Int
    public var triplet: Bool
    public var latched: Bool
    /// "Up", "Down" or "Up & down" when held notes play one at a time; nil when they repeat together.
    public var arp: String?

    public init(division: Int = 2, triplet: Bool = false, latched: Bool = false, arp: String? = nil) {
        self.division = division
        self.triplet = triplet
        self.latched = latched
        self.arp = arp
    }

    public static let divisions = ["1/4", "1/8", "1/16", "1/32"]
    public static let arpStyles = ["Up", "Down", "Up & down"]

    public var rateLabel: String {
        (Self.divisions.indices.contains(division) ? Self.divisions[division] : "1/16") + (triplet ? "T" : "")
    }
}

/// Persistent bottom-bar metadata rendered across both displays.
public struct StatusContext: Equatable {
    public var trackName: String
    public var trackColor: Int
    public var padMode: String
    public var playing: Bool
    public var recording: Bool
    public var tempo: Double
    public var metronome: Bool
    public var autoArm: Bool
    public var deviceLocked: Bool
    public var masterMode: String
    public var stripMode: String
    public var noteRepeat: NoteRepeatStatus?
    public var touchedKnobs: Set<Int>

    public init(trackName: String = "", trackColor: Int = 0, padMode: String = "Drum",
                playing: Bool = false, recording: Bool = false, tempo: Double = 120,
                metronome: Bool = false, autoArm: Bool = false, deviceLocked: Bool = false,
                masterMode: String = "", stripMode: String = "Pitch", noteRepeat: NoteRepeatStatus? = nil,
                touchedKnobs: Set<Int> = []) {
        self.trackName = trackName
        self.trackColor = trackColor
        self.padMode = padMode
        self.playing = playing
        self.recording = recording
        self.tempo = tempo
        self.metronome = metronome
        self.autoArm = autoArm
        self.deviceLocked = deviceLocked
        self.masterMode = masterMode
        self.stripMode = stripMode
        self.noteRepeat = noteRepeat
        self.touchedKnobs = touchedKnobs
    }
}

public struct ControlPage: Decodable, Equatable {
    public struct Row: Decodable, Equatable {
        public let label: String
        public let value: String
        public let selected: Bool?
        public fileprivate(set) var meter: Int?
        public let norm: Double?
        public let bipolar: Bool?
        public let quantized: Bool?
        public let disabled: Bool?
        public let color: Int?
        public let mute: Bool?
        public let solo: Bool?
        public let arm: Bool?
        public let canArm: Bool?
    }
    public let mode: String
    public let generation: Int
    public let title: String?
    /// Right-aligned detail beside the title, such as "Octave 3".
    public let subtitle: String?
    /// Browser folder path shown above the list.
    public let location: String?
    public private(set) var rows: [Row]?
    public let footer: String?
    public let preview: String?
    public let localFile: String?
    public let notes: [Int]?
    public let chords: [[Int]]?
    public let routingNotice: String?
    public let lights: [String]?
    public let padColors: [Int]?
    public let velocities: [Int]?
    public let columns: [String]?
    public let columnColors: [Int]?
    public let scenes: [String]?
    public let softKeys: [Int]?
    public let softLabels: [String]?
    /// Screen buttons whose label is currently switched on.
    public let softActive: [Int]?
    public let banks: [String]?
    public let activeBank: Int?
    public let deviceChain: [String]?
    public let activeDevice: Int?
    public let deviceLocked: Bool?
    public let inRack: Bool?
    public let canDrillIn: Bool?
    public let pads: [String]?
    public let clock: BeatAnchor?

    @discardableResult
    public mutating func applyMeters(_ levels: [Int], generation: Int) -> Bool {
        guard mode == "Mixer", self.generation == generation, rows?.count == levels.count else { return false }
        for index in levels.indices { rows?[index].meter = levels[index] }
        return true
    }
}

public struct PigmentsBrowserView: Equatable {
    public struct Item: Equatable {
        public let name: String
        public let subtitle: String
        public let selected: Bool
        public init(name: String, subtitle: String, selected: Bool) {
            self.name = name
            self.subtitle = subtitle
            self.selected = selected
        }
    }
    public let rows: [Item]
    public let totalCount: Int
    public let selectedIndex: Int
    public let typeFilter: String
    public let charFilter: String
    public let bankFilter: String
    public let presetName: String
    public let author: String
    public let bank: String
    public let types: [String]
    public let characters: [String]
    public let macroNames: [String]
    public let comment: String
    public let autoPreview: Bool
    public let status: String
    public let canLoad: Bool

    public init(rows: [Item], totalCount: Int, selectedIndex: Int, typeFilter: String,
                charFilter: String, bankFilter: String, presetName: String, author: String,
                bank: String, types: [String], characters: [String], macroNames: [String],
                comment: String, autoPreview: Bool, status: String, canLoad: Bool) {
        self.rows = rows
        self.totalCount = totalCount
        self.selectedIndex = selectedIndex
        self.typeFilter = typeFilter
        self.charFilter = charFilter
        self.bankFilter = bankFilter
        self.presetName = presetName
        self.author = author
        self.bank = bank
        self.types = types
        self.characters = characters
        self.macroNames = macroNames
        self.comment = comment
        self.autoPreview = autoPreview
        self.status = status
        self.canLoad = canLoad
    }
}
