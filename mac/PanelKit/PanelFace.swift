import CoreGraphics
import Foundation
import MK3Kit
import PadKit

/// Content of one 480 × 272 panel. The desktop preview and USB encoding share a single CoreGraphics canvas.
///
/// Layout, top to bottom: screen-button labels (0–30), title line (baseline 52), content (64–240),
/// status line (248–272). Colour carries Live's meaning only: track and clip colours, green for
/// playing, red for recording, amber for muted, blue for solo. The selected track's colour is the
/// one accent, used for value arcs and bars.
public enum PanelFace: Equatable {
    case takeCue(title: String, value: String, recording: Bool, accentBeat: Bool)
    case waiting(String, frame: Int? = nil)
    case track(name: String, tempo: Double, status: StatusContext? = nil)
    case transport(playing: Bool, volume: String, status: StatusContext? = nil)
    case clipView(ClipViewData?, playhead: Double?, heldPitches: [UInt8], softLabels: [String], softActive: Set<Int>, status: StatusContext?)
    case controls(ControlPage, panel: Int, status: StatusContext? = nil)
    case browser(ControlPage, detail: Bool, waveform: Waveform?, status: StatusContext? = nil)
    case pigmentsBrowser(PigmentsBrowserView, detail: Bool, waveform: Waveform?, status: StatusContext? = nil)
    /// Sound editor navigation on the left and eight knobs on the right.
    case pigmentsEditor(SoundEditorView, panel: Int, status: StatusContext? = nil)
    case velocities(note: UInt8, name: String, held: Set<Int>, status: StatusContext?)
    case drums(DrumLayout, selectedIndex: Int? = nil, status: StatusContext? = nil)
    case drumDetail(pad: DrumLayout.Pad?, editTrack: String, tempo: Double, playing: Bool, volume: String,
                    recordTarget: String, status: StatusContext? = nil)
    case patternHUD(PatternHUD, panel: Int, status: StatusContext? = nil)
    case marker(panel: Int, frame: Int)

    public struct PatternHUD: Equatable {
        public let startBar: Int
        public let endBar: Int
        public let lengthBars: Double
        public let loopStart: Double
        public let loopLength: Double
        public let bar: Double
        public var playhead: Double
        public var playheadLabel: String
        public let looping: Bool
        public let overdub: Bool
        public let punchIn: Bool
        public let punchOut: Bool
        public let cues: [ArrangeData.Cue]

        public init(startBar: Int, endBar: Int, lengthBars: Double, loopStart: Double, loopLength: Double,
                    bar: Double, playhead: Double, playheadLabel: String, looping: Bool, overdub: Bool,
                    punchIn: Bool, punchOut: Bool, cues: [ArrangeData.Cue] = []) {
            self.startBar = startBar
            self.endBar = endBar
            self.lengthBars = lengthBars
            self.loopStart = loopStart
            self.loopLength = loopLength
            self.bar = bar
            self.playhead = playhead
            self.playheadLabel = playheadLabel
            self.looping = looping
            self.overdub = overdub
            self.punchIn = punchIn
            self.punchOut = punchOut
            self.cues = cues
        }

        /// The ruler on the left display: a window of at least 16 bars around the loop.
        var ruler: (start: Double, span: Double) {
            let barLen = max(1.0, bar)
            let spanBars = max(16.0, ceil(max(lengthBars, 8.0) / 8.0) * 16.0)
            let center = loopStart + loopLength / 2
            return (max(0.0, floor((center / barLen - spanBars / 2) / 4.0) * 4.0 * barLen), spanBars * barLen)
        }

        func rulerX(_ beat: Double) -> CGFloat {
            let r = ruler
            return 20 + CGFloat((beat - r.start) / r.span) * 440
        }

        /// The playhead's column on the ruler, or nil off it.
        public var playheadColumn: Int? {
            let x = rulerX(playhead)
            return x >= 20 && x <= 460 ? Int(x) : nil
        }
    }
}

extension PanelFace {
    // MARK: - Public Rendering API

    public func render(into canvas: CGContext = MK3DisplayProtocol.makeCanvas(antialias: true),
                       replacing previous: PanelFace? = nil) -> CGContext {
        _ = renderDirtyRegions(into: canvas, replacing: previous)
        return canvas
    }

    @discardableResult
    public func renderDirtyRows(into canvas: CGContext, replacing previous: PanelFace? = nil) -> Range<Int> {
        let regions = renderDirtyRegions(into: canvas, replacing: previous)
        guard let first = regions.first else { return 0..<0 }
        let top = regions.reduce(first.y.lowerBound) { min($0, $1.y.lowerBound) }
        let bottom = regions.reduce(first.y.upperBound) { max($0, $1.y.upperBound) }
        return top..<bottom
    }

    @discardableResult
    public func renderDirtyRegions(into canvas: CGContext, replacing previous: PanelFace? = nil) -> [MK3DisplayProtocol.DirtyRect] {
        canvas.saveGState()
        defer { canvas.restoreGState() }
        // SHIFT covers the entire display. No retained update may paint through the legend.
        if let legend = status?.legend, previous?.panel == panel, previous?.status?.legend == legend { return [] }
        if status?.legend == nil, previous?.status?.legend == nil {
            if let regions = renderPigmentsChanges(after: previous, into: canvas) { return regions }
            if let regions = renderPlayheadChange(after: previous, into: canvas) { return regions }
            if let regions = renderMeterChanges(after: previous, into: canvas) { return regions }
            if let rows = renderDrumDetailChanges(after: previous, into: canvas) {
                return rows.isEmpty ? [] : [MK3DisplayProtocol.DirtyRect(x: 0..<canvas.width, y: rows)]
            }
            if let regions = renderDrumSelectionChanges(after: previous, into: canvas) { return regions }
        }

        let full = [MK3DisplayProtocol.DirtyRect(x: 0..<canvas.width, y: 0..<canvas.height)]
        let bounds = CGRect(x: 0, y: 0, width: canvas.width, height: canvas.height)
        Self.fill(bounds, .bg, into: canvas)
        let c = canvas
        if let legend = status?.legend {
            Self.drawLegend(legend, panel: panel, into: c)
            return full
        }
        defer {
            if let menu = status?.buttonMenu {
                Self.fill(Self.box(0, 0, 480, 30), .bg, into: c)
                Self.drawSoftKeys(menu.labels, active: Set(menu.active), panel: panel, into: c)
            }
        }

        switch self {
        case let .waiting(message, frame):
            if let frame, let animation = WaitingAnimation.current, animation.frames.indices.contains(frame) {
                c.draw(animation.frames[frame], in: bounds)
            }
            Self.text("Maschine Live", 240, 120, size: 14, weight: .medium, color: .secondary, align: .center, into: c)
            Self.text(message, 240, 156, size: 26, weight: .bold, width: 440, align: .center, into: c)

        case let .track(name, _, status):
            Self.drawDrumModeButtons(status, panel: 0, into: c)
            Self.fill(Self.box(24, 112, 14, 14), RGB.live(status?.trackColor), radius: 3, into: c)
            Self.text(name, 48, 128, size: 34, weight: .bold, width: 410, into: c)
            Self.text("No Drum Rack", 48, 160, size: 15, weight: .medium, color: .secondary, width: 410, into: c)
            Self.drawStatus(status, panel: 0, showsTrack: false, into: c)

        case let .transport(_, volume, status):
            Self.drawDrumModeButtons(status, panel: 1, into: c)
            Self.text("Volume", 24, 90, size: 14, weight: .medium, color: .secondary, into: c)
            Self.text(volume, 24, 128, size: 34, weight: .bold, into: c)
            Self.drawStatus(status, panel: 1, into: c)

        case let .clipView(view, beat, held, labels, active, status):
            Self.drawSoftKeys(labels, active: active, panel: 1, repeatState: status?.noteRepeat, local: true, into: c)
            if let view { Self.drawClip(view, beat: beat, held: held, into: c) }
            else { Self.drawTitle("Select a MIDI clip", into: c) }
            Self.drawStatus(status, panel: 1, into: c)
        case let .controls(page, panel, status):
            renderControls(page: page, panel: panel, status: status, into: c)

        case let .browser(page, detail, waveform, status):
            renderPlacesBrowser(page: page, detail: detail, waveform: waveform, status: status, into: c)

        case let .pigmentsBrowser(view, detail, waveform, status):
            renderPigmentsBrowser(view: view, detail: detail, waveform: waveform, status: status, into: c)

        case let .pigmentsEditor(view, panel, status):
            renderPigmentsEditor(view: view, panel: panel, status: status, into: c)

        case let .drums(layout, selectedOverride, status):
            Self.drawDrumModeButtons(status, panel: 0, into: c)
            let selected = Self.effectiveSelection(layout, override: selectedOverride)
            for (index, pad) in layout.pads.prefix(16).enumerated() {
                Self.drawDrumPad(index, pad, selected: index == selected, into: c)
            }

        case let .velocities(note, name, held, status):
            Self.drawDrumModeButtons(status, panel: 1, into: c)
            Self.text("16 Velocities", 12, 51, size: 17, weight: .semibold, into: c)
            Self.text(Self.noteName(note) + "  " + name, 468, 51, size: 15, weight: .medium,
                      color: .secondary, width: 311, align: .right, into: c)
            for pad in 0..<16 {
                let x = CGFloat(8 + (pad % 4) * 117)
                let y = CGFloat(61 + (pad / 4) * 46)
                let down = held.contains(pad)
                let level = PadBank.level(pad)
                Self.fill(Self.box(x, y, 112, 41), down ? .text : .raised, radius: 5, into: c)
                Self.fill(Self.box(x + 6, y + 35, 100 * CGFloat(level) / 127, 3),
                          down ? .bg : RGB.live(status?.trackColor), radius: 1, into: c)
                Self.text(String(level), x + 56, y + 25, size: 19, weight: .semibold,
                          color: down ? .bg : .text, align: .center, into: c)
            }
            Self.drawStatus(status, panel: 1, into: c)

        case let .drumDetail(pad, editTrack, _, _, volume, recordTarget, status):
            Self.drawDrumModeButtons(status, panel: 1, into: c)
            Self.drawDrumHeader(pad, into: c)
            Self.fill(Self.box(12, 118, 456, 1), .high, into: c)
            for (i, kv) in [("Track", editTrack), ("Volume", volume)].enumerated() {
                let x = CGFloat(12 + i * 228)
                Self.text(kv.0, x, 148, size: 13, weight: .medium, color: .secondary, into: c)
                Self.text(kv.1, x, 174, size: 20, weight: .semibold, width: 216, into: c)
            }
            if !recordTarget.isEmpty {
                Self.fill(Self.box(12, 197, 8, 8), .rec, radius: 4, into: c)
                Self.text(recordTarget, 28, 205, size: 13, weight: .medium, color: .secondary, width: 440, into: c)
            }
            Self.drawStatus(status, panel: 1, into: c)

        case let .takeCue(title, value, recording, accentBeat):
            let accent: RGB = recording ? .rec : accentBeat ? .mute : .text
            Self.fill(Self.box(12, 16, 456, 240), .surface, radius: 12, into: c)
            Self.fill(Self.box(12, 16, 8, 240), accent, into: c)
            Self.text(title, 240, 83, size: 26, weight: .semibold, color: accent, width: 422, align: .center, into: c)
            Self.text(value, 240, 193, size: 80, weight: .bold, width: 430, align: .center, into: c)
        case let .patternHUD(hud, panel, status):
            Self.renderPatternHUD(hud, panel: panel, status: status, into: c)
        case let .marker(panel, frame):
            canvas.setFillColor(red: panel == 0 ? 0.4 : 0, green: 0.1, blue: panel == 1 ? 0.5 : 0, alpha: 1)
            canvas.fill(bounds)
            canvas.setFillColor(gray: 1, alpha: 1)
            canvas.fill(CGRect(x: (frame * (panel + 1) * 20) % 460, y: panel == 0 ? 41 : 173, width: 16, height: 37))
        }
        return full
    }
}
