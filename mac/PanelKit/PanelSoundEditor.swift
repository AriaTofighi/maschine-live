import CoreGraphics
import Foundation
import MK3Kit

// MARK: - Pigments editor

extension PanelFace {
    /// Mod source colours by catalog group: keyboard pink, envelopes orange, LFOs yellow, Functions green, Random
    /// purple, Combinate red, macros cyan.
    static func sourceColor(_ group: String) -> RGB {
        switch group {
        case "key": return RGB(0xFF6FB5)
        case "env": return RGB(0xFF9A3C)
        case "lfo": return RGB(0xF2D338)
        case "func": return RGB(0x4FD47A)
        case "rand": return RGB(0xA77BFF)
        case "comb": return RGB(0xFF5A5A)
        case "macro": return RGB(0x3FD0E8)
        default: return .secondary
        }
    }

    /// Where the Phase 5 drawings go: left display, below the section title.
    static let pigmentsVisualizationRect = box(4, 92, 472, 148)

    /// One arc per routed source (at most four), outside the dial: from the knob's value by the route's depth, so a route of
    /// -50 % reaches back half the range and +100 % to the end. Bipolar around 0.5: the matrix stores 0.5 as no modulation.
    /// A route with no depth yet shows as a dot at the knob's value. Staged routes are dashed.
    static func drawModRings(_ rings: [SoundEditorView.Ring], center: CGPoint, norm: Double, into c: CGContext) {
        guard !rings.isEmpty else { return }
        let start: CGFloat = 5 * .pi / 4, sweep: CGFloat = 3 * .pi / 2
        let n = max(0, min(1, CGFloat(norm)))
        c.saveGState()
        c.setLineCap(.round)
        for (i, ring) in rings.prefix(4).enumerated() {
            let color = sourceColor(ring.color)
            // Kept clear of the label above the dial: four rings end 27 px out.
            let radius = 20.5 + CGFloat(i) * 2.2
            let depth = CGFloat((ring.amount - 0.5) * 2)
            let end = max(0, min(1, n + depth))
            c.setStrokeColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
            c.setLineWidth(2)
            c.setLineDash(phase: 0, lengths: ring.staged ? [3, 2] : [])
            if abs(end - n) < 0.01 {
                let a = start - n * sweep
                c.setFillColor(red: color.r, green: color.g, blue: color.b, alpha: 1)
                c.fillEllipse(in: CGRect(x: center.x + radius * cos(a) - 1.5, y: center.y + radius * sin(a) - 1.5, width: 3, height: 3))
            } else {
                c.addArc(center: center, radius: radius, startAngle: start - n * sweep, endAngle: start - end * sweep, clockwise: end > n)
                c.strokePath()
            }
        }
        c.restoreGState()
    }

    private static func drawEditorTile(_ tile: SoundEditorView.Tile, col: Int, row: Int, touched: Bool, accent: RGB, into c: CGContext) {
        let x = CGFloat(4 + col * 118)
        let top = CGFloat(36 + row * 90)
        let card = box(x, top, 114, 86)
        let cx = card.midX
        switch tile.state {
        case .empty:
            fill(card, .surface.mixed(into: .bg, 0.35), radius: 8, into: c)
        case .hidden:
            fill(card, .bg, radius: 8, into: c)
            stroke(card, tile.target ? .ring : .high, radius: 8, width: 1.5, into: c)
            text(tile.label, cx, top + 17, size: 12, weight: .medium, color: .tertiary, width: 104, align: .center, into: c)
            text("Not in window", cx, top + 52, size: 12, weight: .medium, color: .tertiary, width: 104, align: .center, into: c)
            if !tile.value.isEmpty {
                text(tile.value, cx, top + 70, size: 11, weight: .semibold, width: 104, align: .center, into: c)
            } else if !tile.rings.isEmpty {
                let routes = tile.rings.count == 1 ? "1 route" : "\(tile.rings.count) routes"
                text(routes, cx, top + 70, size: 11, weight: .medium, color: .secondary, width: 104, align: .center, into: c)
            } else {
                text("D8 adds it", cx, top + 70, size: 11, weight: .medium, color: .tertiary, width: 104, align: .center, into: c)
            }
        case .live:
            fill(card, touched || tile.target ? .high : .surface, radius: 8, into: c)
            text(tile.label, cx, top + 17, size: 12, weight: touched ? .semibold : .medium,
                 color: touched ? .text : .secondary, width: 104, align: .center, into: c)
            let center = CGPoint(x: cx, y: H - (top + 48))
            drawDial(center: center, radius: 18, norm: tile.norm, bipolar: tile.bipolar,
                     accent: accent, track: touched ? .ring : .high, width: 4, into: c)
            drawModRings(tile.rings, center: center, norm: tile.norm, into: c)
            text(tile.value, cx, top + 81, size: touched ? 15 : 14, weight: .semibold, width: 106, align: .center, into: c)
        }
        if tile.state != .empty {
            fill(box(x + 5, top + 24, 18, 18), touched ? accent : .high, radius: 5, into: c)
            text(String(row * 4 + col + 1), x + 14, top + 37, size: 12, weight: .bold,
                 color: touched ? accent.foreground : .secondary, align: .center, into: c)
        }
    }

    private static func drawVisualization(_ viz: SoundEditorView.Visualization, accent: RGB, into c: CGContext) {
        let area = pigmentsVisualizationRect
        fill(area, .surface, radius: 8, into: c)
        let hex = UInt32(max(0, min(1, accent.r)) * 255 + 0.5) << 16 | UInt32(max(0, min(1, accent.g)) * 255 + 0.5) << 8
            | UInt32(max(0, min(1, accent.b)) * 255 + 0.5)
        if PigmentsDrawings.draw(viz.drawing, title: viz.title, detail: viz.detail, in: area, accent: hex, into: c) { return }
        text(viz.title, area.midX, 148, size: 24, weight: .bold, width: 440, align: .center, into: c)
        text(viz.detail, area.midX, 176, size: 14, weight: .medium, color: .secondary, width: 440, align: .center, into: c)
    }

    private static func drawEditorMenu(_ view: SoundEditorView, into c: CGContext) {
        text(view.menuTitle ?? "", 12, 106, size: 13, weight: .semibold, color: .secondary, width: 456, into: c)
        let visible = 5
        let selected = view.menuRows.firstIndex { $0.selected } ?? 0
        let first = max(0, min(max(0, view.menuRows.count - visible), selected - visible + 1))
        for (i, row) in view.menuRows.dropFirst(first).prefix(visible).enumerated() {
            let top = CGFloat(114 + i * 23)
            if row.selected { fill(box(4, top, 472, 22), .high, radius: 5, into: c) }
            let trailing = row.detail.isEmpty ? 0 : text(row.detail, 462, top + 16, size: 13, weight: .medium,
                                                         color: row.staged ? .mute : .secondary, width: 230, align: .right, into: c) + 12
            text(row.title, 14, top + 16, size: 15, weight: row.selected ? .semibold : .medium,
                 color: row.selected ? .text : .secondary, width: 440 - trailing, into: c)
        }
    }

    private static func drawModGrid(_ view: SoundEditorView, into c: CGContext) {
        text("Mod assign · " + (view.modTarget ?? "no knob touched"), 12, 102, size: 14, weight: .semibold,
             width: 340, into: c)
        if view.modPages > 1 {
            text("Sources \(view.modPage + 1) of \(view.modPages)", 468, 102, size: 12, weight: .medium,
                 color: .tertiary, width: 130, align: .right, into: c)
        }
        for index in view.chips.indices {
            // Pad 1 is bottom-left, so the first four chips go on the bottom row.
            let col = index % 4, row = 3 - index / 4
            let x = CGFloat(4 + col * 118), top = CGFloat(108 + row * 30)
            let chip = view.chips[index]
            guard !chip.label.isEmpty else { continue }
            let color = sourceColor(chip.color)
            fill(box(x, top, 114, 27), chip.routed ? color : color.mixed(into: .bg, 0.22), radius: 6, into: c)
            if chip.active { stroke(box(x, top, 114, 27), .text, radius: 6, width: 2, into: c) }
            let ink: RGB = chip.routed ? color.foreground : .text
            text(chip.label, x + 8, top + 18, size: 12, weight: .semibold, color: ink,
                 width: chip.amount.isEmpty ? 98 : 62, into: c)
            if !chip.amount.isEmpty {
                text(chip.amount, x + 106, top + 18, size: 12, weight: .semibold, color: ink, width: 40, align: .right, into: c)
            }
        }
    }

    func renderPigmentsChanges(after previous: PanelFace?, into c: CGContext) -> [MK3DisplayProtocol.DirtyRect]? {
        guard case let .pigmentsEditor(view, panel, status) = self,
              case let .pigmentsEditor(old, priorPanel, priorStatus) = previous, panel == priorPanel,
              status?.legend == nil else { return nil }
        var comparableStatus = priorStatus
        comparableStatus?.touchedKnobs = status?.touchedKnobs ?? []
        guard Self.statusEqualForPanel(status, comparableStatus, panel: panel) else { return nil }

        var comparable = old
        comparable.tiles = view.tiles
        comparable.visualization = view.visualization
        guard comparable == view else { return nil }
        let accent = RGB.live(status?.trackColor)
        if panel == 0 {
            guard view.menuTitle == nil, view.modTarget == nil, view.chips.isEmpty,
                  view.visualization != old.visualization else { return [] }
            let area = Self.pigmentsVisualizationRect
            Self.fill(area, .bg, into: c)
            Self.drawVisualization(view.visualization, accent: accent, into: c)
            return [Self.dirty(area)]
        }
        guard view.tiles.count == old.tiles.count else { return nil }
        var regions = [MK3DisplayProtocol.DirtyRect]()
        for (i, tile) in view.tiles.prefix(8).enumerated() {
            let touched = status?.touchedKnobs.contains(i) == true
            guard tile != old.tiles[i] || touched != (priorStatus?.touchedKnobs.contains(i) == true) else { continue }
            let col = i % 4, row = i / 4
            let area = Self.box(CGFloat(4 + col * 118), CGFloat(36 + row * 90), 114, 86).insetBy(dx: -1, dy: -1)
            Self.fill(area, .bg, into: c)
            Self.drawEditorTile(tile, col: col, row: row, touched: touched, accent: accent, into: c)
            regions.append(Self.dirty(area))
        }
        return regions
    }

    func renderPigmentsEditor(view: SoundEditorView, panel: Int, status: StatusContext?, into c: CGContext) {
        let accent = RGB.live(status?.trackColor)
        var active = Set([view.activeButton].compactMap { $0 })
        if view.d8Highlighted { active.insert(7) }
        Self.drawSoftKeys(view.buttonLabels, active: active, panel: panel, repeatState: status?.noteRepeat, into: c)

        if panel == 0 {
            for (i, group) in view.groups.prefix(4).enumerated() {
                let x = CGFloat(4 + i * 118)
                if i == view.activeGroup {
                    Self.fill(Self.box(x, 34, 114, 20), .high, radius: 5, into: c)
                    Self.text(group, x + 57, 49, size: 12.5, weight: .semibold, width: 104, align: .center, into: c)
                } else {
                    Self.text(group, x + 57, 49, size: 12.5, weight: .medium, color: .tertiary, width: 104, align: .center, into: c)
                }
            }
            let detail = Self.measure(view.sectionDetail, size: 13, weight: .medium)
            Self.text(view.sectionDetail, 468, 80, size: 13, weight: .medium, color: .secondary, width: 230, align: .right, into: c)
            Self.text(view.sectionTitle, 12, 80, size: 20, weight: .semibold, width: 440 - min(230, detail), into: c)
            if view.modTarget != nil || !view.chips.isEmpty {
                Self.drawModGrid(view, into: c)
                Self.text(view.modRoutes, 12, 242, size: 12, weight: .medium, color: .secondary, width: 456, into: c)
            } else if view.menuTitle != nil {
                Self.drawEditorMenu(view, into: c)
            } else {
                Self.drawVisualization(view.visualization, accent: accent, into: c)
            }
        } else {
            for (i, tile) in view.tiles.prefix(8).enumerated() {
                Self.drawEditorTile(tile, col: i % 4, row: i / 4, touched: status?.touchedKnobs.contains(i) == true,
                                    accent: accent, into: c)
            }
            if let blend = view.blend {
                Self.fill(Self.box(12, 217, 456, 6), .high, radius: 3, into: c)
                Self.fill(Self.box(12, 217, max(6, 456 * CGFloat(max(0, min(1, blend.fraction)))), 6), accent, radius: 3, into: c)
                Self.text(blend.label, 240, 240, size: 13, weight: .semibold, width: 456, align: .center, into: c)
            } else {
                Self.text(view.footer, 12, 240, size: 13, weight: .medium,
                          color: view.footerWarning ? .mute : .secondary, width: 456, into: c)
            }
        }
        Self.drawStatus(status, panel: panel, into: c)
    }
}
