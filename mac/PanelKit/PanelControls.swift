import CoreGraphics
import MK3Kit
import PadKit

extension PanelFace {
    // MARK: - Mixer

    private static func mixerMeterRect(col: Int) -> CGRect { box(CGFloat(col * 120 + 26), 74, 6, 120) }

    private static func drawMeter(_ level: Int?, col: Int, into c: CGContext) {
        let area = mixerMeterRect(col: col)
        // Live sends 0–8; draw 12 segments.
        let lit = Int((Double(max(0, min(8, level ?? 0))) * 1.5).rounded())
        fill(area, .surface, into: c)
        for s in 0..<12 {
            let color: RGB = s < lit ? (s >= 11 ? .rec : s >= 8 ? .mute : .play) : .meterOff
            fill(CGRect(x: area.minX, y: area.minY + CGFloat(s) * 10, width: area.width, height: 8), color, into: c)
        }
    }

    private static func mixerCardColor(_ row: ControlPage.Row, touched: Bool) -> RGB {
        touched ? .high : row.selected == true ? .raised : .surface
    }

    func renderMeterChanges(after previous: PanelFace?, into canvas: CGContext) -> [MK3DisplayProtocol.DirtyRect]? {
        guard case let .controls(page, panel, stA) = self, page.mode == "Mixer",
              case let .controls(old, oldPanel, stB) = previous, oldPanel == panel, old.mode == "Mixer",
              Self.statusEqualForPanel(stA, stB, panel: panel),
              let rows = page.rows, let prior = old.rows, rows.count == prior.count else { return nil }
        var comparable = old
        comparable.applyMeters(rows.map { $0.meter ?? 0 }, generation: old.generation)
        guard rendersSame(as: .controls(comparable, panel: panel, status: stB)) else { return nil }
        var regions = [MK3DisplayProtocol.DirtyRect]()
        for index in rows.indices where index / 4 == panel && rows[index].meter != prior[index].meter {
            let col = index % 4
            let touched = stA?.touchedKnobs.contains(index) == true
            let area = Self.mixerMeterRect(col: col)
            Self.fill(area, Self.mixerCardColor(rows[index], touched: touched), into: canvas)
            Self.drawMeter(rows[index].meter, col: col, into: canvas)
            regions.append(Self.dirty(area))
        }
        return regions
    }
}

extension PanelFace {
    // MARK: - Control Pages

    /// Keep the four values under their own encoders while editing a selection or a curve.
    private static func studioPanel(_ page: ControlPage, panel: Int, accent: RGB, status: StatusContext?, into c: CGContext) {
        let rows = page.rows ?? []
        let first = 4 * panel
        fill(box(5, 64, 470, 112), .surface, radius: 6, into: c)
        drawStudioPlot(page, panel: panel, accent: accent, status: status, strip: nil, into: c)
        for col in 0..<4 where first+col < rows.count {
            let row = rows[first+col]
            let x = CGFloat(col * 120 + 60)
            let marker = row.automation == 1 ? "● " : row.automation == 2 ? "○ " : ""
            text(marker + row.label, x, 201, size: 13, weight: .medium, color: .secondary, width: 113, align: .center, into: c)
            text(row.value, x, 226, size: 16, weight: .semibold, color: .text, width: 113, align: .center, into: c)
        }
    }

    static func drawStudioPlot(_ page: ControlPage, panel: Int, accent: RGB, status: StatusContext?,
                                       strip: StripClip?, into c: CGContext) {
        let rows = page.rows ?? []
        let picture = page.picture ?? []
        if strip != nil {
            fill(box(16, 66, 448, 108), .surface, into: c)
        }
        for i in 0...16 {
            let gx = 16 + 28 * Double(i)
            guard strip?.intersects(gx, gx + 1) ?? true else { continue }
            fill(box(gx, 72, 1, 96), i % 4 == 0 ? .ring : .high, into: c)
        }
        if page.workspace == "Events", picture.count >= 4 {
            for i in stride(from: 0, through: picture.count - 4, by: 4) {
                let start = 16 + 448 * (2 * picture[i] - Double(panel))
                let end = min(464, start + 896 * picture[i+1])
                let x = max(16, start)
                guard end > x else { continue }
                let width = max(2, end - x - 1)
                guard strip?.intersects(x, x + width) ?? true else { continue }
                let y = 159 - 85 * picture[i+2]
                fill(box(x, y, width, 8), picture[i+3] > 0 ? .text : accent, radius: 2, into: c)
            }
        } else if page.workspace == "Slices", !picture.isEmpty {
            if let peaks = page.samplePeaks {
                let half = peaks.count / 2
                let samples = panel == 0 ? peaks.prefix(half) : peaks.dropFirst(half)
                let expanded = samples.flatMap { [$0, $0] }
                drawWaveform(Waveform(peaks: expanded, seconds: 0), top: 64, height: 112, into: c)
            }
            for i in picture.indices.reversed() {
                let position = 2 * CGFloat(picture[i]) - CGFloat(panel)
                guard position >= 0, position <= 1 else { continue }
                fill(box(20 + position*440, 68, i == 0 ? 3 : 1, 104),
                     i == 0 ? .text : i < 3 ? .onLight : accent, into: c)
            }
        } else if page.workspace == "Automation", panel == 1, picture.count > 3 {
            let width = 448 / Double(picture.count-3)
            for (index, value) in picture.dropFirst(3).enumerated() {
                let x = 16 + Double(index) * width
                guard strip?.intersects(x, x + width) ?? true else { continue }
                fill(box(x, 160-84*value, width, 4), .text, into: c)
            }
        } else if page.workspace == "Automation", picture.count >= 3 {
            let count = Int(max(2, min(128, picture[2])))
            for i in 0..<count {
                let value = picture[0] + (picture[1]-picture[0]) * Double(i) / Double(count-1)
                let w = 448 / CGFloat(count)
                fill(box(16 + CGFloat(i)*w, 160-84*CGFloat(value), w, 4), accent, into: c)
            }
        } else if page.workspace == "Lock", let value = picture.first {
            fill(box(44, 117, 392, 6), .ring, radius: 3, into: c)
            fill(box(44, 117, 392 * CGFloat(value), 6), accent, radius: 3, into: c)
            fill(box(38 + 392 * CGFloat(value), 110, 12, 20), .text, radius: 4, into: c)
            text("A", 18, 126, size: 16, weight: .bold, color: .text, into: c)
            text("B", 449, 126, size: 16, weight: .bold, color: .text, into: c)
        } else {
            for i in 0..<min(8, rows.count) {
                guard let v = rows[i].norm else { continue }
                let height = 2 + 88 * CGFloat(max(0, min(1, v)))
                fill(box(22 + 56 * CGFloat(i), 166-height, 44, height), i/4 == panel ? accent : .ring, radius: 2, into: c)
            }
        }
        let playhead = hasStudioPlayhead(page, panel: panel) ? eventsPlayhead(page.eventsColumn, panel: panel) : 0..<0
        if !playhead.isEmpty {
            fill(box(Double(playhead.lowerBound), 66, Double(playhead.count), 108),
                 status?.recording == true ? .rec : .play, into: c)
        }
    }

    func renderControls(page: ControlPage, panel: Int, status: StatusContext?, into c: CGContext) {
        let accent = RGB.live(status?.trackColor)
        Self.drawSoftKeys(page.softLabels ?? [], active: Set(page.softActive ?? []), panel: panel, repeatState: status?.noteRepeat, into: c)

        switch page.mode {
        case "Arrange":
            if let data = page.arrange {
                Self.drawArrangement(data, panel: panel, column: page.arrangementColumn,
                                     playheadLabel: page.arrangePlayheadLabel, status: status, strip: nil, into: c)
            }
        case "Device", "Channel":
            if panel == 0 {
                var detail = page.subtitle ?? ""
                if page.mode == "Device" && page.deviceLocked == true { detail = "Locked" }
                Self.drawTitle((page.inRack == true ? "In rack · " : "") + (page.title ?? page.mode), detail: detail, into: c)
            } else if page.mode == "Device", let footer = page.footer, !footer.isEmpty {
                // A warning about the device (an unconfigured plug-in) outranks the chain.
                Self.text(footer, 12, 52, size: 13, weight: .semibold, color: .mute, width: 456, into: c)
            } else if page.mode == "Device" {
                Self.drawChain(page, into: c)
            } else {
                Self.drawTitle(page.footer ?? "", into: c)
            }
            if page.picture != nil || page.workspace == "Effect" {
                Self.studioPanel(page, panel: panel, accent: accent, status: status, into: c)
                break
            }
            let rows = page.rows ?? []
            for col in 0..<4 {
                let index = panel * 4 + col
                Self.drawKnob(col: col, row: index < rows.count ? rows[index] : nil, accent: accent,
                              touched: status?.touchedKnobs.contains(index) == true, into: c)
            }

        case "Mixer":
            renderMixer(page: page, panel: panel, status: status, into: c)

        case "Step":
            if panel == 0 {
                Self.drawTitle(page.title ?? "Step", detail: page.subtitle ?? "", into: c)
                renderStepGrid(page: page, accent: accent, into: c)
            } else {
                Self.drawTitle(page.footer ?? "", into: c)
                let rows = page.rows ?? []
                for col in 0..<4 {
                    Self.drawKnob(col: col, row: col < rows.count ? rows[col] : nil, accent: accent,
                                  touched: status?.touchedKnobs.contains(col) == true, into: c)
                }
            }

        case "Session":
            renderSession(page: page, panel: panel, into: c)

        default: // Keys, Chords
            if panel == 0 { Self.drawTitle(page.title ?? page.mode, detail: page.subtitle ?? "", into: c) }
            else if let r = status?.noteRepeat, r.arp != nil, r.latched {
                // The arp's buttons have no room for Latch, so the right display names it.
                Self.drawTitle("", detail: "Arp latched", into: c)
            }
            renderNotePads(page: page, panel: panel, into: c)
        }
        if page.mode == "Arrange", panel == 0, let label = page.arrange?.targetLabel, var targetStatus = status {
            // The track list already shows the selected track: the left slot names the target clip.
            targetStatus.trackName = label
            Self.drawStatus(targetStatus, panel: panel, into: c)
        } else {
            // The Device page names its lock next to the device, so the status line needn't repeat it.
            Self.drawStatus(status, panel: panel, omit: page.mode == "Device" && page.deviceLocked == true ? ["Locked"] : [],
                            into: c)
        }
    }

    private static func drawChain(_ page: ControlPage, into c: CGContext) {
        let banks = page.banks?.count ?? 0
        let detail = banks > 8 ? "Page \((page.activeBank ?? 0) / 8 + 1) of \((banks + 7) / 8)" : ""
        let limit: CGFloat = detail.isEmpty ? 468 : 330
        var x: CGFloat = 12
        let chain = page.deviceChain ?? []
        // A lone device is already the left display's title; the chain only earns its line with neighbours to show.
        if chain.count <= 1 { drawTitle("", detail: detail, into: c); return }
        for (i, name) in chain.enumerated() {
            let active = i == page.activeDevice
            guard x < limit - 20 else { break }
            x += text(name, x, 52, size: 13, weight: active ? .semibold : .medium,
                      color: active ? .text : .tertiary, width: limit - x, into: c)
            if i < chain.count - 1 {
                x += 6
                x += text("›", x, 52, size: 13, weight: .medium, color: .tertiary, into: c) + 6
            }
        }
        text(detail, 468, 52, size: 13, weight: .medium, color: .secondary, width: 130, align: .right, into: c)
    }

    private func renderMixer(page: ControlPage, panel: Int, status: StatusContext?, into c: CGContext) {
        let rows = page.rows ?? []
        for col in 0..<4 {
            let index = panel * 4 + col
            let x = CGFloat(col * 120 + 4)
            guard index < rows.count else { continue }
            let row = rows[index]
            let touched = status?.touchedKnobs.contains(index) == true
            Self.fill(Self.box(x, 34, 112, 206), Self.mixerCardColor(row, touched: touched), radius: 8, into: c)
            let chip = RGB.live(row.color)
            Self.fill(Self.box(x + 6, 40, 100, 22), chip, radius: 5, into: c)
            Self.text((row.automation == 1 ? "● " : row.automation == 2 ? "○ " : "") + row.label, x + 56, 56, size: 13, weight: .semibold, color: chip.foreground, width: 88, align: .center, into: c)

            Self.drawMeter(row.meter, col: col, into: c)
            let norm = max(0, min(1, CGFloat(row.norm ?? 0)))
            let rail = Self.box(x + 60, 74, 4, 120)
            if row.bipolar == true {
                let bar = Self.box(x + 40, 130, 44, 4)
                Self.fill(bar, .rail, radius: 2, into: c)
                let mid = bar.midX, target = bar.minX + norm * bar.width
                Self.fill(CGRect(x: min(mid, target), y: bar.minY, width: max(2, abs(target - mid)), height: 4), .secondary, radius: 2, into: c)
                Self.fill(CGRect(x: target - 3, y: bar.midY - 7, width: 6, height: 14), .text, radius: 2, into: c)
            } else {
                Self.fill(rail, .rail, radius: 2, into: c)
                Self.fill(CGRect(x: rail.minX, y: rail.minY, width: 4, height: max(2, rail.height * norm)), .secondary, radius: 2, into: c)
                let thumbY = rail.minY + rail.height * norm - 4
                Self.fill(CGRect(x: rail.midX - 14, y: thumbY, width: 28, height: 8), .text, radius: 3, into: c)
            }
            Self.text(row.value, x + 56, 212, size: touched ? 17 : 15, weight: .semibold, width: 104, align: .center, into: c)
            let flags: [(String, Bool, RGB)] = [("M", row.mute == true, .mute), ("S", row.solo == true, .solo), ("R", row.arm == true, .rec)]
            for (i, flag) in flags.enumerated() {
                let fx = x + 20 + CGFloat(i) * 26
                if flag.1 { Self.fill(Self.box(fx - 2, 220, 22, 16), flag.2, radius: 4, into: c) }
                Self.text(flag.0, fx + 9, 232, size: 11.5, weight: .semibold, color: flag.1 ? .dark : .tertiary, align: .center, into: c)
            }
        }
    }

    static func stepCellRect(_ index: Int) -> CGRect {
        box(CGFloat((index % 4) * 120 + 4), CGFloat(64 + (index / 4) * 45), 112, 40)
    }

    static func drawStepCell(_ index: Int, pads: [String], lights: [String], velocities: [Int],
                                     stepPlayhead: Int?, accent: RGB, into c: CGContext) {
        let x = CGFloat((index % 4) * 120 + 4), top = CGFloat(64 + (index / 4) * 45)
        let r = Self.box(x, top, 112, 40)
        let state = index < lights.count ? lights[index] : "empty"
        let velocity = index < velocities.count ? velocities[index] : 0
        let selected = state == "root"
        let on = velocity > 0
        let fillColor: RGB = selected ? .text : state == "off" ? .bg : on ? .high : .surface
        Self.fill(r, fillColor, radius: 6, into: c)
        if stepPlayhead == index || state == "playhead" {
            Self.stroke(r, .play, radius: 6, width: 2, into: c)
        }
        if on {
            let width = max(6, 92 * CGFloat(velocity) / 127)
            Self.fill(Self.box(x + 10, top + 28, width, 4), selected ? .bg : accent, radius: 2, into: c)
            Self.text("\(velocity)", x + 10, top + 20, size: 13, weight: .semibold, color: selected ? .bg : .text, into: c)
        }
        let label = pads[index]
        if !label.isEmpty && label != "●" {
            Self.text(label, x + 102, top + 20, size: 11.5, weight: .medium,
                      color: selected ? .onLight : .tertiary, width: 60, align: .right, into: c)
        }
    }

    private func renderStepGrid(page: ControlPage, accent: RGB, into c: CGContext) {
        guard let pads = page.pads, pads.count == 16 else {
            Self.text(page.footer ?? "Select a looping MIDI clip", 240, 150, size: 17, weight: .medium,
                      color: .secondary, width: 440, align: .center, into: c)
            return
        }
        let lights = page.lights ?? []
        let velocities = page.velocities ?? []
        for index in 0..<16 {
            Self.drawStepCell(index, pads: pads, lights: lights, velocities: velocities,
                              stepPlayhead: page.stepPlayhead, accent: accent, into: c)
        }
    }

    private func renderSession(page: ControlPage, panel: Int, into c: CGContext) {
        let pads = page.pads ?? []
        let lights = page.lights ?? []
        let colors = page.padColors ?? []
        let columns = page.columns ?? []
        let columnColors = page.columnColors ?? []
        for col in 0..<2 {
            let column = panel * 2 + col
            let x = CGFloat(col * 240 + 4)
            if column < columns.count {
                let tc = RGB.live(columnColors.indices.contains(column) ? columnColors[column] : 0)
                Self.fill(Self.box(x + 2, 40, 10, 10), tc, radius: 2, into: c)
                Self.text(columns[column], x + 18, 50, size: 14, weight: .semibold, width: 210, into: c)
            }
            guard pads.count == 16 else { continue }
            for row in 0..<4 {
                let index = row * 4 + column
                let top = CGFloat(60 + row * 46)
                let r = Self.box(x, top, 232, 42)
                let state = index < lights.count ? lights[index] : "empty"
                if state == "empty" || state == "off" {
                    Self.fill(r, .surface, radius: 6, into: c)
                    continue
                }
                let clip = RGB.live(index < colors.count ? colors[index] : 0)
                let solid = state == "playing" || state == "record"
                let fillColor = solid ? clip : clip.mixed(into: .bg, 0.38)
                Self.fill(r, fillColor, radius: 6, into: c)
                let fg = solid ? clip.foreground : .text
                let glyph = ["playing": "▶", "record": "●", "queued": "▷"][state] ?? ""
                var textX = x + 14
                if !glyph.isEmpty {
                    let glyphColor: RGB = state == "record" ? (clip.luminance > 0.55 ? RGB(0xB00000) : .text) : fg
                    Self.text(glyph, x + 14, top + 27, size: 13, weight: .semibold, color: glyphColor, into: c)
                    textX = x + 34
                }
                let trailing = state == "queued" ? "Next" : ""
                let trailingWidth = trailing.isEmpty ? 0 : Self.text(trailing, x + 220, top + 27, size: 12, weight: .medium,
                                                                     color: .secondary, align: .right, into: c) + 10
                Self.text(pads[index], textX, top + 27, size: 16, weight: .semibold, color: fg,
                          width: x + 220 - textX - trailingWidth, into: c)
            }
        }
    }

    private func renderNotePads(page: ControlPage, panel: Int, into c: CGContext) {
        guard panel == 0, let pads = page.pads, pads.count == 16 else { return }
        let lights = page.lights ?? []
        for index in pads.indices {
            let col = index % 4, row = index / 4
            let x = CGFloat(col * 120 + 4), top = CGFloat(62 + row * 46)
            let state = lights.indices.contains(index) ? lights[index] : ""
            let root = state == "root"
            Self.fill(Self.box(x, top, 112, 42), root ? .high : .surface, radius: 5, into: c)
            let off = state == "off" || state == "empty"
            Self.text(pads[index], x + 56, top + 26, size: 15, weight: root ? .bold : .medium,
                      color: off ? .tertiary : root ? .text : .secondary,
                      width: 104, align: .center, into: c)
        }
    }
}
