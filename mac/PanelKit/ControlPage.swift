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
/// Labels for D1–D8 while the PATTERN or EVENTS menu is pinned. Drawn over the page's own labels.
public struct ButtonMenu: Equatable {
    public var labels: [String]
    public var active: Set<Int>

    public init(labels: [String], active: Set<Int> = []) {
        self.labels = labels
        self.active = active
    }
}

/// One line of the hold-SHIFT legend: a hardware button and what it does here.
public struct LegendLine: Equatable {
    public var button: String
    public var action: String

    public init(_ button: String, _ action: String) {
        self.button = button
        self.action = action
    }
}

public struct StatusContext: Equatable {
    public var trackName: String
    public var trackColor: Int
    public var padMode: String
    public var playing: Bool
    public var recording: Bool
    public var arrangementRecord: Bool
    public var tempo: Double
    public var metronome: Bool
    public var autoArm: Bool
    public var deviceLocked: Bool
    public var masterMode: String
    public var stripMode: String
    public var noteRepeat: NoteRepeatStatus?
    public var touchedKnobs: Set<Int>
    /// A short confirmation or explanation for the last action. Replaces the right display's bottom line.
    public var toast: String?
    /// The selected MIDI track could receive the pads. Drum shows Make playable on D8.
    public var canMakePlayable: Bool
    /// Drum D5: the knobs edit the focused pad ("Pad") or the whole kit ("Kit"). Nil hides the label.
    public var knobScope: String?
    /// Drum D6 is available when Live provides a clip view.
    public var drumClipAvailable: Bool
    public var arranger: Bool
    public var layering: Bool
    public var punchIn: Bool
    public var punchOut: Bool
    public var backToArranger: Bool
    public var canCaptureMidi: Bool
    public var arrangeHudActive: Bool
    /// Replaces the D1–D8 labels while a modifier menu is held.
    public var buttonMenu: ButtonMenu?
    /// Replaces both displays with what each button does on this page while SHIFT is held.
    public var legend: [LegendLine]?
    /// "REC · bar 2 / 4" or "Overdub" while a take records where the pads play.
    public var recordLabel: String?

    public init(trackName: String = "", trackColor: Int = 0, padMode: String = "Drum",
                playing: Bool = false, recording: Bool = false, arrangementRecord: Bool = false, tempo: Double = 120,
                metronome: Bool = false, autoArm: Bool = false, deviceLocked: Bool = false,
                masterMode: String = "", stripMode: String = "Pitch", noteRepeat: NoteRepeatStatus? = nil,
                touchedKnobs: Set<Int> = [], toast: String? = nil, canMakePlayable: Bool = false,
                buttonMenu: ButtonMenu? = nil, legend: [LegendLine]? = nil, recordLabel: String? = nil,
                knobScope: String? = nil, drumClipAvailable: Bool = false,
                arranger: Bool = false, layering: Bool = true, punchIn: Bool = false, punchOut: Bool = false,
                backToArranger: Bool = false, canCaptureMidi: Bool = false, arrangeHudActive: Bool = false) {
        self.trackName = trackName
        self.trackColor = trackColor
        self.padMode = padMode
        self.playing = playing
        self.recording = recording
        self.arrangementRecord = arrangementRecord
        self.tempo = tempo
        self.metronome = metronome
        self.autoArm = autoArm
        self.deviceLocked = deviceLocked
        self.masterMode = masterMode
        self.stripMode = stripMode
        self.noteRepeat = noteRepeat
        self.touchedKnobs = touchedKnobs
        self.toast = toast
        self.canMakePlayable = canMakePlayable
        self.buttonMenu = buttonMenu
        self.legend = legend
        self.recordLabel = recordLabel
        self.knobScope = knobScope
        self.drumClipAvailable = drumClipAvailable
        self.arranger = arranger
        self.layering = layering
        self.punchIn = punchIn
        self.punchOut = punchOut
        self.backToArranger = backToArranger
        self.canCaptureMidi = canCaptureMidi
        self.arrangeHudActive = arrangeHudActive
    }
}

public struct ControlPage: Decodable, Equatable {
    public struct Row: Decodable, Equatable {
        public fileprivate(set) var label: String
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
        public let automation: Int?
    }
    public let mode: String
    public var pageMode: PageMode? { PageMode(rawValue: mode) }
    public let workspace: String?
    public private(set) var generation: Int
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
    public private(set) var lights: [String]?
    public private(set) var padColors: [Int]?
    public private(set) var velocities: [Int]?
    public private(set) var columns: [String]?
    public private(set) var columnColors: [Int]?
    public let scenes: [String]?
    public let softKeys: [Int]?
    public private(set) var softLabels: [String]?
    /// Screen buttons whose label is currently switched on.
    public private(set) var softActive: [Int]?
    public let banks: [String]?
    public let activeBank: Int?
    public let deviceChain: [String]?
    public let activeDevice: Int?
    public let deviceLocked: Bool?
    public let inRack: Bool?
    public let canDrillIn: Bool?
    public private(set) var pads: [String]?
    public private(set) var clock: BeatAnchor?
    /// Step: the active HID pad index (0..<16) highlighted as the playhead on the left display.
    public var stepPlayhead: Int?
    /// Events / Automation: where the edited clip is playing, in beats from the start of the drawn window.
    public var playheadClock: PlayheadClock?
    /// Events (0..<896 across both panels) or Automation (448..<896 on panel 1): playhead column, set as it moves.
    public var eventsColumn: Int?
    /// What the sound knobs edit on a pad page: "Kit", a drum pad's name, "Instrument" or "Track".
    public var arrange: ArrangeData?
    public var arrangementColumn: Int?
    /// Arrange knob HUD: live bar.beat readout for Knob 4 ("Playhead") while the HUD is shown.
    public var arrangePlayheadLabel: String?
    public var picture: [Double]?
    public var samplePeaks: [Float]?
    public let scope: String?
    /// Track owning the sound knobs on a pad page, so per-track macro names follow the performance track.
    public let track: String?

    /// Ignore only data drawn by the other panel or represented by a playhead column.
    /// All other fields, including future additions, participate in synthesized equality.
    func panelContent(_ panel: Int, hud: Bool) -> ControlPage {
        var page = self
        let start = panel * 4
        page.softLabels = softLabels.map { Array($0.dropFirst(start).prefix(4)) }
        page.generation = 0 // Command targeting only.
        page.softActive = (start..<(start + 4)).filter { softActive?.contains($0) == true }
        page.clock = nil
        page.playheadClock = nil
        page.eventsColumn = nil
        page.arrangementColumn = nil
        page.arrange = nil // Compared separately, ignoring anchor timestamps.
        if !hud || panel == 1 { page.arrangePlayheadLabel = nil }
        if workspace != nil { return page }
        switch pageMode {
        case .session:
            func half<T>(_ values: [T]?) -> [T]? {
                guard let values, values.count == 16 else { return values }
                return values.indices.filter { $0 % 4 / 2 == panel }.map { values[$0] }
            }
            page.pads = half(pads)
            page.lights = half(lights)
            page.padColors = half(padColors)
            page.columns = columns.map { Array($0.dropFirst(panel * 2).prefix(2)) }
            page.columnColors = columnColors.map { Array($0.dropFirst(panel * 2).prefix(2)) }
        case .step:
            if panel == 0 { page.rows = nil }
            else {
                page.pads = nil
                page.lights = nil
                page.velocities = nil
                page.stepPlayhead = nil
            }
        case .keys, .chords:
            if panel == 1 { page.pads = nil; page.lights = nil }
        case .device, .channel, .mixer:
            if picture == nil { page.rows = rows.map { Array($0.dropFirst(start).prefix(4)) } }
        default: break
        }
        return page
    }

    /// Build an ephemeral Device-style knob overlay (e.g., for Arrangement loop brace editing while PATTERN is pinned).
    public static func knobOverlay(title: String, subtitle: String?, rows: [(label: String, value: String, norm: Double)],
                                   footer: String? = nil) -> ControlPage {
        let built = rows.map { item in
            Row(label: item.label, value: item.value, selected: nil, meter: nil, norm: item.norm,
                bipolar: false, quantized: false, disabled: item.label.isEmpty, color: nil,
                mute: nil, solo: nil, arm: nil, canArm: nil, automation: nil)
        }
        return ControlPage(mode: "Device", workspace: nil, generation: 0, title: title, subtitle: subtitle, location: nil,
                           rows: built, footer: footer, preview: nil, localFile: nil, notes: nil, chords: nil,
                           routingNotice: nil, lights: nil, padColors: nil, velocities: nil, columns: nil,
                           columnColors: nil, scenes: nil, softKeys: nil, softLabels: nil, softActive: nil,
                           banks: nil, activeBank: nil, deviceChain: nil, activeDevice: nil, deviceLocked: nil,
                           inRack: nil, canDrillIn: nil, pads: nil, clock: nil, playheadClock: nil, scope: nil, track: nil)
    }

    /// The same page with knob labels renamed, such as Pigments' "Macro 1" to the preset's macro name.
    public func relabeled(_ names: [String: String]) -> ControlPage {
        var page = self
        for index in (page.rows ?? []).indices {
            if let name = page.rows?[index].label, let renamed = names[name], !renamed.isEmpty {
                page.rows?[index].label = renamed
            }
        }
        return page
    }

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
