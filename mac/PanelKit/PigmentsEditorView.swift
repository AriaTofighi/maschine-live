import Foundation

/// Everything the Pigments editor shows on the two displays. The host builds one per refresh; `PanelFace.pigmentsEditor`
/// draws the left half (navigation, section, structure menu or mod-assign grid) and the right half (eight knob tiles
/// and the footer) from it.
public struct PigmentsEditorView: Equatable {
    /// One routed mod source on a knob tile, drawn as an arc around the dial from the knob's value by the route's depth.
    /// `staged` arcs are dashed.
    public struct Ring: Equatable {
        public var color: String
        public var staged: Bool
        /// The route's amount as the matrix stores it: 0.5 is no modulation, 1 is +100 % of the range, 0 is -100 %.
        public var amount: Double
        public init(color: String, staged: Bool = false, amount: Double = 0.5) {
            self.color = color
            self.staged = staged
            self.amount = amount
        }
    }

    public struct Tile: Equatable {
        public enum State: Equatable { case live, hidden, empty }
        public var state: State
        public var label: String
        public var value: String
        public var norm: Double
        public var bipolar: Bool
        /// The last touched knob, which SAMPLING routes to.
        public var target: Bool
        public var rings: [Ring]

        public init(state: State = .empty, label: String = "", value: String = "", norm: Double = 0, bipolar: Bool = false,
                    target: Bool = false, rings: [Ring] = []) {
            self.state = state
            self.label = label
            self.value = value
            self.norm = norm
            self.bipolar = bipolar
            self.target = target
            self.rings = rings
        }
    }

    public struct MenuRow: Equatable {
        public var title: String
        public var detail: String
        public var selected: Bool
        public var staged: Bool
        public init(title: String, detail: String = "", selected: Bool = false, staged: Bool = false) {
            self.title = title
            self.detail = detail
            self.selected = selected
            self.staged = staged
        }
    }

    /// One of the 16 mod source pads while SAMPLING is held.
    public struct Chip: Equatable {
        public var label: String
        public var color: String
        /// Already routed to the target parameter.
        public var routed: Bool
        /// The route the target knob's turn edits.
        public var active: Bool
        public var amount: String
        public init(label: String, color: String, routed: Bool = false, active: Bool = false, amount: String = "") {
            self.label = label
            self.color = color
            self.routed = routed
            self.active = active
            self.amount = amount
        }
    }

    /// The area under the section title. `drawing` says what to draw (envelope, filter response, LFO, engine, FX chain...);
    /// without one the area shows `title` and `detail` as text.
    public struct Visualization: Equatable {
        public var kind: String
        public var title: String
        public var detail: String
        public var drawing: PigmentsDrawing
        public init(kind: String = "", title: String = "", detail: String = "",
                    drawing: PigmentsDrawing = .none) {
            self.kind = kind
            self.title = title
            self.detail = detail
            self.drawing = drawing
        }
    }

    public struct Blend: Equatable {
        public var fraction: Double
        public var label: String
        public init(fraction: Double, label: String) {
            self.fraction = fraction
            self.label = label
        }
    }

    public var groups: [String]
    public var activeGroup: Int
    public var sectionTitle: String
    public var sectionDetail: String
    /// Eight labels for D1...D8. D8 is "Structure", "Apply" or "Make editable".
    public var buttonLabels: [String]
    public var activeButton: Int?
    /// D8 is lit: edits staged, the menu open or a rebuild running.
    public var d8Highlighted = false
    public var visualization: Visualization
    public var menuTitle: String?
    public var menuRows: [MenuRow]
    public var menuHint: String
    public var modTarget: String?
    public var chips: [Chip]
    public var modPage: Int
    /// How many pages of sources SHIFT flips between (Pigments has two, Live's synths one).
    public var modPages = 2
    public var modRoutes: String
    public var blend: Blend?
    public var tiles: [Tile]
    public var footer: String
    public var footerWarning: Bool

    public init(groups: [String] = [], activeGroup: Int = 0, sectionTitle: String = "", sectionDetail: String = "",
                buttonLabels: [String] = Array(repeating: "", count: 8), activeButton: Int? = nil,
                visualization: Visualization = Visualization(), menuTitle: String? = nil, menuRows: [MenuRow] = [],
                menuHint: String = "", modTarget: String? = nil, chips: [Chip] = [], modPage: Int = 0, modRoutes: String = "",
                blend: Blend? = nil, tiles: [Tile] = Array(repeating: Tile(), count: 8), footer: String = "",
                footerWarning: Bool = false) {
        self.groups = groups
        self.activeGroup = activeGroup
        self.sectionTitle = sectionTitle
        self.sectionDetail = sectionDetail
        self.buttonLabels = buttonLabels
        self.activeButton = activeButton
        self.visualization = visualization
        self.menuTitle = menuTitle
        self.menuRows = menuRows
        self.menuHint = menuHint
        self.modTarget = modTarget
        self.chips = chips
        self.modPage = modPage
        self.modRoutes = modRoutes
        self.blend = blend
        self.tiles = tiles
        self.footer = footer
        self.footerWarning = footerWarning
    }
}
