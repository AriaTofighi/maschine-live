import CoreGraphics
import Foundation
import MK3Kit

extension PanelFace {
    /// One or two horizontal clip bands for strip-only playhead redraws (avoiding bounding-box expansion on loop wraps).
    struct StripClip {
        let first: ClosedRange<Double>
        let second: ClosedRange<Double>?

        init(_ strips: [CGRect]) {
            let pad = 1.0
            first = (Double(strips[0].minX) - pad)...(Double(strips[0].maxX) + pad)
            second = strips.count > 1 ? (Double(strips[1].minX) - pad)...(Double(strips[1].maxX) + pad) : nil
        }

        @inline(__always)
        func intersects(_ x0: Double, _ x1: Double) -> Bool {
            if x0 <= first.upperBound && x1 >= first.lowerBound { return true }
            if let second, x0 <= second.upperBound && x1 >= second.lowerBound { return true }
            return false
        }
    }

    static func hasStudioPlayhead(_ page: ControlPage, panel: Int) -> Bool {
        if page.workspace == "Events" { return page.picture != nil }
        if page.workspace == "Automation" { return panel == 1 && (page.picture?.count ?? 0) > 3 }
        return false
    }

    static func patternHUDStatusEqual(_ a: StatusContext?, _ b: StatusContext?, panel: Int) -> Bool {
        statusEqualForPanel(a, b, panel: panel, firstKnobs: true)
    }

    static func drawClip(_ view: ClipViewData, beat: Double?, held: [UInt8],
                                 strip: StripClip? = nil, into c: CGContext) {
        let length = view.loopEnd - view.loopStart
        guard length > 0, view.bar > 0 else { return }
        let accent = RGB.live(view.color)
        let recording = view.showsRecording
        let bars = max(1, ceil(length/view.bar))
        if strip == nil {
            text(view.name, 6, 48, size: 15, weight: .semibold, width: 316, into: c)
            text((recording ? "● REC · " : "") + String(format: "%.0f bars", bars), 474, 48,
                 color: recording ? .rec : .secondary, width: 148, align: .right, into: c)
        }
        if view.audio {
            drawAudioClip(view, beat: beat, accent: accent, strip: strip, into: c)
            return
        }

        let heldNotes = recording ? held.map(Int.init) : []
        let drumPitches: [Int]
        let melodicLow: Int
        let melodicHigh: Int
        let pitchCount: Int
        if view.isDrum {
            drumPitches = Set(view.lanes.map(\.pitch) + heldNotes).sorted(by: >)
            melodicLow = 0; melodicHigh = -1
            pitchCount = drumPitches.count
        } else {
            let low = max(0, min(127, min(view.minPitch, heldNotes.min() ?? 127)))
            let high = max(low, min(127, max(view.maxPitch, heldNotes.max() ?? 0)))
            drumPitches = []
            melodicLow = low; melodicHigh = high
            pitchCount = high - low + 1
        }
        let height = 174.0 / Double(max(1, pitchCount))
        if strip != nil {
            fill(box(54, 54, 422, 188), .bg, into: c)
        }
        let rowX = strip == nil ? 4.0 : 54.0
        let rowW = strip == nil ? 470.0 : 420.0
        for i in 0..<pitchCount {
            let pitch = view.isDrum ? drumPitches[i] : (melodicHigh - i)
            let y = 68 + Double(i)*height
            fill(box(rowX, y, rowW, height), i.isMultiple(of: 2) ? .surface : .bg, into: c)
            if strip == nil {
                if view.isDrum {
                    let lane = view.lanes.first { $0.pitch == pitch }
                    fill(box(5, y, 3, height), .live(lane?.color ?? view.color), into: c)
                    let size = min(11, height - 1)
                    text(lane?.name ?? "\(pitch)", 10, y + height / 2 + size * 0.35, size: size, width: 41, into: c)
                } else if pitch.isMultiple(of: 12) {
                    fill(box(54, y+height-1, 420, 1), .high, into: c)
                    text(noteName(UInt8(pitch)), 7, y+height, size: 10, color: .secondary, width: 43, into: c)
                }
            } else if !view.isDrum && pitch.isMultiple(of: 12) {
                fill(box(54, y+height-1, 420, 1), .high, into: c)
            }
        }
        fill(box(54, 54, 420, 14), .surface, into: c)
        let barStride = max(1, ceil(bars/16))
        for bar in stride(from: 0.0, to: bars, by: barStride) {
            let x = 54 + bar*view.bar/length*420
            if strip?.intersects(x, x + 1) ?? true {
                fill(box(x, 54, 1, 188), .high, into: c)
            }
            if strip?.intersects(x + 2, x + 25) ?? true {
                text(String(format: "%.0f", bar+1), x+2, 65, size: 9, color: .secondary, width: 23, into: c)
            }
        }
        if length <= 96 {
            for beat in stride(from: 1.0, to: length, by: 1) where beat.truncatingRemainder(dividingBy: view.bar) != 0 {
                let bx = 54 + beat/length*420
                guard strip?.intersects(bx, bx + 1) ?? true else { continue }
                fill(box(bx, 68, 1, 174), .raised, into: c)
            }
        }
        c.saveGState()
        c.clip(to: box(54, 68, 420, 174))
        let hasLanes = !view.lanes.isEmpty
        for n in view.notes where n.count == 5 && n[0] >= 0 && n[0] < 128 {
            let x = 54+max(0, n[1])/length*420
            let w = min(474-x, max(3, n[2]/length*420))
            guard w > 0, strip?.intersects(x, x + w) ?? true else { continue }
            let pitch = Int(n[0])
            let row: Int
            if !view.isDrum {
                guard pitch >= melodicLow && pitch <= melodicHigh else { continue }
                row = melodicHigh - pitch
            } else {
                guard let found = drumPitches.firstIndex(of: pitch) else { continue }
                row = found
            }
            let rect = box(x, 69+Double(row)*height, w, max(1, height-2))
            let lane = hasLanes ? view.lanes.first { $0.pitch == pitch } : nil
            let color = (lane.map { RGB.live($0.color) } ?? accent).mixed(into: .bg, 0.45+0.55*n[3]/127)
            if n[4] == 0 { fill(rect, color, radius: 2, into: c) }
            else { stroke(rect, color, radius: 2, width: 1, into: c) }
        }
        c.restoreGState()
        if let column = view.column(at: beat) {
            let x = Double(column)
            fill(box(x, 54, 2, 188), recording ? .rec : view.playing ? .play : .secondary, into: c)
            for pitch in heldNotes {
                let row: Int? = view.isDrum ? drumPitches.firstIndex(of: pitch) : (pitch >= melodicLow && pitch <= melodicHigh ? melodicHigh - pitch : nil)
                if let row {
                    let top = 69 + Double(row) * height
                    fill(box(x, top, min(6, 476 - x), min(242 - top, max(1, height - 2))), .text, radius: 1, into: c)
                }
            }
        }
    }

    private static func drawAudioClip(_ view: ClipViewData, beat: Double?, accent: RGB,
                                      strip: StripClip? = nil, into c: CGContext) {
        let area = box(16, 62, 448, 128)
        if strip != nil { fill(area, .bg, into: c) }
        fill(area, .surface, radius: 8, into: c)
        if let waveform = view.waveform, !waveform.peaks.isEmpty {
            let mid = H - (62 + 64)
            let waveColor = accent.mixed(into: .text, 0.35)
            c.setFillColor(red: waveColor.r, green: waveColor.g, blue: waveColor.b, alpha: 1)
            let step = 440.0 / Double(waveform.peaks.count)
            let width = max(1.5, step - 1.5)
            for (i, peak) in waveform.peaks.enumerated() {
                let x = 20 + Double(i) * step
                guard strip?.intersects(x, x + width) ?? true else { continue }
                let h = max(2, CGFloat(min(1, peak)) * 108)
                c.fill(CGRect(x: x, y: mid - h / 2, width: width, height: h))
            }
        } else {
            text("Audio clip", 240, 130, size: 14, weight: .medium, color: .tertiary, width: 420, align: .center, into: c)
        }
        if let column = view.column(at: beat) {
            fill(box(Double(column), 62, 2, 128), view.showsRecording ? .rec : view.playing ? .play : .secondary, into: c)
        }
        guard strip == nil else { return }
        var badges = [(String, RGB)]()
        if view.muted == true { badges.append(("Muted", .mute)) }
        if view.warping == true { badges.append(("Warp", .play)) }
        if view.looping == true { badges.append(("Loop", .text)) }
        if let gain = view.gainText, !gain.isEmpty { badges.append((gain, .secondary)) }
        if let pitch = view.pitchCoarse, pitch != 0 {
            badges.append((pitch > 0 ? "+\(pitch) st" : "\(pitch) st", .secondary))
        }
        var bx: CGFloat = 16
        for (label, color) in badges {
            let w = measure(label, size: 12, weight: .semibold) + 14
            guard bx + w <= 464 else { break }
            fill(box(bx, 206, w, 22), .raised, radius: 5, into: c)
            text(label, bx + w / 2, 221, size: 12, weight: .semibold, color: color, width: w - 6, align: .center, into: c)
            bx += w + 8
        }
    }

    /// Events draws the clip across both displays (448 columns each, starting 16 in);
    /// Automation's Session envelope occupies panel 1's 448 columns (448..<896).
    static func eventsPlayhead(_ column: Int?, panel: Int) -> Range<Int> {
        guard let column else { return 0..<0 }
        let start = 16 + column - 448 * panel
        return start >= 16 && start < 464 ? start..<min(464, start + 2) : 0..<0
    }

    static func arrangementPlayhead(_ column: Int?, panel: Int, wide: Bool) -> Range<Int> {
        guard let column else { return 0..<0 }
        let local = column - panel * 480
        let start = max(panel == 0 ? 84 : 0, local)
        let rightLimit = wide && panel == 0 ? 480 : 476
        let end = min(rightLimit, local + 2)
        return start < end ? start..<end : 0..<0
    }

    static func drawArrangement(_ data: ArrangeData, panel: Int, column: Int?,
                                        playheadLabel: String?, status: StatusContext?,
                                        strip: StripClip?, into c: CGContext) {
        guard panel == 0 || data.wide else { return }
        let origin = Double(panel*480)
        let left = panel == 0 ? 84.0 : 0.0
        let right = data.wide && panel == 0 ? 480.0 : 476.0
        let rows = data.rowCount
        let height = 192.0 / Double(rows)   // 48, 32 or 24 px
        let compact = rows > 4
        guard (1...32).contains(data.viewBars), data.bar > 0 else { return }
        let count = data.viewBars * (data.wide ? 2 : 1)
        func x(_ beat: Double) -> Double { data.x(beat) - origin }
        if strip != nil {
            fill(box(left, 32, right - left, 212), .bg, into: c)
        }
        for (i, track) in data.tracks.prefix(rows).enumerated() {
            let top = 52+Double(i)*height
            fill(box(left, top, right-left, height-2), i.isMultiple(of: 2) ? .surface : .raised, into: c)
            if strip == nil && panel == 0 {
                fill(box(4, top, 78, height-2), track.selected ? .high : .surface, radius: 4, into: c)
                let trackColor = RGB.live(track.color)
                fill(box(4, top, 4, height-2), trackColor, into: c)
                let hasGroup = track.group?.isEmpty == false
                let nameWidth: CGFloat = hasGroup ? (rows == 8 ? 44 : 48) : (rows == 8 ? 56 : 68)
                text(track.name, 11, top + (rows == 8 ? 13 : 16), size: rows == 8 ? 9.5 : compact ? 10.5 : 12, width: nameWidth, into: c)
                if let group = track.group, !group.isEmpty {
                    let pillW: CGFloat = 14, pillH: CGFloat = rows == 8 ? 12 : 14
                    let pillTop = top + (rows == 8 ? 3 : 4)
                    fill(box(64, pillTop, pillW, pillH), trackColor, radius: 3, into: c)
                    text(group, 64 + pillW / 2, pillTop + (rows == 8 ? 10 : 11), size: rows == 8 ? 9 : 10,
                         weight: .bold, color: trackColor.foreground, width: 12, align: .center, into: c)
                }
                var badgeX = 12.0
                for (active, label, color) in [(track.mute, "M", RGB.mute), (track.solo, "S", .solo), (track.arm, "R", .rec)] where active {
                    if rows == 8 { fill(box(56 + badgeX, top+9, 4, 4), color, radius: 2, into: c) }
                    else if compact { fill(box(badgeX, top+21, 5, 5), color, radius: 2, into: c) }
                    else { text(label, badgeX, top+35, size: 11, color: color, into: c) }
                    badgeX += rows == 8 ? 5 : 14
                }
            }
        }
        // Cue names and bar numbers share the ruler: a cue's name wins, and bar numbers under it are skipped.
        var cueSpans = [ClosedRange<Double>]()
        for cue in data.cues ?? [] {
            let pos = x(cue.time)
            guard pos >= left && pos < right - 2 else { continue }
            guard strip?.intersects(pos - 2, pos + 96) ?? true else { continue }
            let drawCue = strip?.intersects(pos - 2, pos + 64) ?? true
            if drawCue { fill(box(pos, 38, 2, 14), .mute, into: c) }
            if !cue.name.isEmpty, pos + 4 < right - 20 {
                let maxW = min(56, right - pos - 6)
                let w = drawCue
                    ? text(cue.name, pos + 4, 49, size: 9.5, weight: .semibold, color: .mute, width: maxW, into: c)
                    : min(maxW, measure(cue.name, size: 9.5, weight: .semibold))
                cueSpans.append((pos - 2)...(pos + 4 + w + 3))
            } else {
                cueSpans.append((pos - 2)...(pos + 3))
            }
        }
        let barLabelStep = max(1, data.viewBars/8)
        for n in 0..<count {
            let beat = data.viewStart + Double(n)*data.bar
            let pos = x(beat)
            guard pos >= left && pos < right else { continue }
            if strip?.intersects(pos, pos + 1) ?? true {
                fill(box(pos, 39, 1, 205), .high, into: c)
            }
            if n.isMultiple(of: barLabelStep), strip?.intersects(pos + 2, pos + 32) ?? true {
                let label = String(format: "%.0f", floor(beat/data.bar)+1)
                let span = (pos + 2)...(pos + 2 + measure(label, size: 10, weight: .semibold))
                if !cueSpans.contains(where: { $0.overlaps(span) }) {
                    text(label, pos+2, 49, size: 10, width: 30, into: c)
                }
            }
        }
        c.saveGState()
        c.clip(to: box(left, 52, right - left, 192))
        for (i, track) in data.tracks.prefix(rows).enumerated() {
            let top = 54+Double(i)*height
            let clipHeight = height - (rows == 8 ? 4 : 6)
            for clip in track.clips {
                let clipStart = x(clip.start), clipEnd = x(clip.end)
                let start = max(left, clipStart), end = min(right, clipEnd)
                guard end > start else { continue }
                let drawLeft = max(left - 4, clipStart)
                let drawRight = end + min(4, clipEnd - end)
                guard strip?.intersects(drawLeft, drawRight) ?? true else { continue }
                let color = RGB.live(clip.color).mixed(into: .bg, clip.muted ? 0.21 : track.mute ? 0.42 : 1)
                fill(box(drawLeft, top, drawRight - drawLeft, clipHeight),
                     color, radius: rows == 8 ? 3 : 4, into: c)
                if clip.loopLen > 0.05 {
                    var seam = clip.start + clip.loopLen
                    while seam < clip.end - 0.01 {
                        let sx = x(seam)
                        if sx > start + 2 && sx < end - 2 && (strip?.intersects(sx, sx + 1) ?? true) {
                            fill(box(sx, top + 2, 1, max(2, clipHeight - 4)), .bg, into: c)
                        }
                        seam += clip.loopLen
                    }
                }
                if clip.muted || clip.targeted, end - start > 3 {
                    stroke(box(start+1, top+1, end-start-2, height - (rows == 8 ? 6 : 8)),
                           clip.targeted ? .text : .tertiary, radius: 3, width: clip.targeted ? 2 : 1, into: c)
                }
                if end-start >= 26, panel == 0 || clipStart >= left, strip?.intersects(start + 4, end - 4) ?? true {
                    let prefix = clip.muted && end - start >= 68 ? "Off · " : ""
                    text(prefix + clip.name, start+4, top+height/2, size: rows == 8 ? 9.5 : 11, color: color.foreground, width: end-start-8, into: c)
                }
            }
        }
        c.restoreGState()
        let start = x(data.loopStart), end = x(data.loopStart+data.loopLength)
        let loopL = max(left, start), loopR = min(right, end)
        if loopR > loopL && (strip?.intersects(loopL, loopR) ?? true) {
            fill(box(loopL, 32, loopR - loopL, 6), data.loopOn ? .text : .tertiary, into: c)
        }
        for edge in [start, end] where edge >= left && edge < right && (strip?.intersects(edge, edge + 1) ?? true) {
            fill(box(edge, 38, 1, 206), .tertiary, into: c)
        }
        let playhead = arrangementPlayhead(column, panel: panel, wide: data.wide)
        if !playhead.isEmpty {
            fill(box(Double(playhead.lowerBound), 32, Double(playhead.count), 212),
                 data.recording ? .rec : data.playing ? .play : .text, into: c)
        }
        guard strip == nil else { return }
        if status?.arrangeHudActive == true, let knobs = data.knobs, !knobs.isEmpty {
            let touched = status?.touchedKnobs ?? []
            let startIdx = panel == 1 ? 4 : (!data.wide && touched.contains(where: { $0 >= 4 }) ? 4 : 0)
            fill(box(0, 214, 480, 32), .bg, into: c)
            let accent = RGB.live(status?.trackColor)
            for col in 0..<4 {
                let idx = startIdx + col
                let cx = CGFloat(col * 120 + 4)
                let card = box(cx, 216, 112, 28)
                let isTouched = touched.contains(idx)
                fill(card, isTouched ? .high : .surface, radius: 5, into: c)
                if isTouched { stroke(card, accent, radius: 5, width: 1.5, into: c) }
                if idx < knobs.count, !knobs[idx].label.isEmpty {
                    let value = idx == 3 ? (playheadLabel ?? knobs[idx].value) : knobs[idx].value
                    text(knobs[idx].label, cx + 56, 227, size: 9.5, weight: .medium,
                         color: isTouched ? .text : .secondary, width: 102, align: .center, into: c)
                    text(value, cx + 56, 240, size: 11, weight: .semibold,
                         color: isTouched ? accent : .text, width: 102, align: .center, into: c)
                }
            }
        }
    }

    private static let patternPlayheadCardRect = box(364, 66, 112, 114)

    private static func drawPatternHUDCard(col: Int, title: String, value: String, color: RGB,
                                           accent: RGB, touched: Bool, into c: CGContext) {
        let cx = CGFloat(col * 120 + 4)
        let rect = box(cx, 66, 112, 114)
        if touched {
            fill(rect, .high, radius: 8, into: c)
            stroke(rect, accent, radius: 8, width: 1.5, into: c)
        }
        text(title, cx + 56, 94, size: 13, weight: .medium, color: touched ? .text : .secondary, width: 100, align: .center, into: c)
        text(value, cx + 56, 150, size: 22, weight: .bold, color: color, width: 100, align: .center, into: c)
    }

    private static func drawPatternRuler(_ hud: PatternHUD, accent: RGB, status: StatusContext?,
                                         strip: StripClip?, into c: CGContext) {
        if strip != nil {
            fill(box(20, 82, 442, 100), .surface, into: c)
        }
        let barLen = max(1.0, hud.bar)
        let (viewStart, viewSpan) = hud.ruler
        let spanBars = viewSpan / barLen
        func rx(_ beat: Double) -> CGFloat { hud.rulerX(beat) }
        // Cue names win the ruler; a bar number that would run into one is skipped.
        var cueSpans = [ClosedRange<CGFloat>]()
        for cue in hud.cues {
            let cx = rx(cue.time)
            guard cx >= 20 && cx <= 458 else { continue }
            guard strip?.intersects(Double(cx) - 2, Double(cx) + 96) ?? true else { continue }
            let w = cue.name.isEmpty ? 0 : min(52, measure(cue.name, size: 9, weight: .semibold))
            cueSpans.append((cx - 2)...(cx + 4 + w + 3))
        }
        let strideBars = max(1, Int(spanBars / 8))
        for n in stride(from: 0, through: Int(spanBars), by: strideBars) {
            let beat = viewStart + Double(n) * barLen
            let px = rx(beat)
            if strip?.intersects(Double(px), Double(px) + 1) ?? true {
                fill(box(px, 86, 1, 92), .high, into: c)
            }
            if strip?.intersects(Double(px) + 3, Double(px) + 35) ?? true {
                let label = String(Int(floor(beat / barLen)) + 1)
                let span = (px + 3)...(px + 3 + measure(label, size: 10, weight: .semibold))
                if !cueSpans.contains(where: { $0.overlaps(span) }) {
                    text(label, px + 3, 98, size: 10, color: .secondary, width: 32, into: c)
                }
            }
        }
        if hud.punchIn {
            let preStart = max(viewStart, hud.loopStart - barLen)
            let preX = rx(preStart), preEnd = rx(hud.loopStart)
            if preEnd > preX && (strip?.intersects(Double(preX), Double(preEnd)) ?? true) {
                fill(box(preX, 114, preEnd - preX, 34), RGB.solo.mixed(into: .bg, 0.35), radius: 3, into: c)
            }
        }
        let ls = max(20, min(460, rx(hud.loopStart)))
        let le = max(20, min(460, rx(hud.loopStart + hud.loopLength)))
        if le > ls && (strip?.intersects(Double(ls), Double(le)) ?? true) {
            fill(box(ls, 112, le - ls, 38), (hud.looping ? accent : .tertiary).mixed(into: .bg, 0.65), radius: 5, into: c)
            fill(box(ls, 106, le - ls, 5), hud.looping ? .text : .tertiary, radius: 2, into: c)
        }
        for cue in hud.cues {
            let cx = rx(cue.time)
            guard cx >= 20 && cx <= 458 else { continue }
            guard strip?.intersects(Double(cx), Double(cx) + 56) ?? true else { continue }
            fill(box(cx, 82, 2, 16), .mute, into: c)
            if !cue.name.isEmpty {
                text(cue.name, cx + 4, 92, size: 9, weight: .semibold, color: .mute, width: 52, into: c)
            }
        }
        if let column = hud.playheadColumn {
            fill(box(Double(column), 82, 2, 100), status?.recording == true ? .rec : status?.playing == true ? .play : .text, into: c)
        }
    }

    static func renderPatternHUD(_ hud: PatternHUD, panel: Int, status: StatusContext?, into c: CGContext) {
        let accent = RGB.live(status?.trackColor)
        if panel == 0 {
            let len = hud.lengthBars
            let lenText = abs(len.rounded() - len) < 0.05
                ? "\(Int(len.rounded())) bar\(Int(len.rounded()) == 1 ? "" : "s")"
                : String(format: "%.2g bars", len)
            let spanText = hud.startBar == hud.endBar ? "Bar \(hud.startBar)" : "Bars \(hud.startBar)–\(hud.endBar)"
            // The length shows on its D1–D4 button when it is a preset; the title names it only otherwise.
            let menu = status?.buttonMenu
            let lit = menu.map { m in m.active.compactMap { m.labels.indices.contains($0) ? m.labels[$0] : nil } } ?? []
            drawTitle(hud.looping ? "Loop · \(spanText)" : "Loop Off · \(spanText)", detail: lit.contains(lenText) ? "" : lenText, into: c)

            let area = box(12, 74, 456, 116)
            fill(area, .surface, radius: 8, into: c)
            drawPatternRuler(hud, accent: accent, status: status, strip: nil, into: c)
        } else {
            // Replace/Layer and Punch are lit on D6/D7 while PATTERN is pinned, so neither the title nor the status repeats them.
            drawTitle("Loop & Playhead", into: c)
            let cards: [(String, String, RGB)] = [
                ("Position", hud.startBar == hud.endBar ? "Bar \(hud.startBar)" : "\(hud.startBar)–\(hud.endBar)", .text),
                ("Start", "Bar \(hud.startBar)", .text),
                ("End", "Bar \(hud.endBar)", .text),
                ("Playhead", hud.playheadLabel, status?.playing == true ? .play : .text)
            ]
            for (col, card) in cards.enumerated() {
                drawPatternHUDCard(col: col, title: card.0, value: card.1, color: card.2,
                                   accent: accent, touched: status?.touchedKnobs.contains(col) == true, into: c)
            }
        }
        drawStatus(status, panel: panel, omit: ["Replace", "Layer", "Punch"], into: c)
    }

    private enum PlayheadUpdate {
        case strips([CGRect])
        case stepCells([Int])
        case patternCard
    }

    /// True when the only change since `previous` is a moving playhead, which redraws only its affected strips/cells.
    public func movesOnlyPlayhead(after previous: PanelFace?) -> Bool { playheadUpdate(after: previous) != nil }

    func renderPlayheadChange(after previous: PanelFace?, into c: CGContext) -> [MK3DisplayProtocol.DirtyRect]? {
        guard let update = playheadUpdate(after: previous) else { return nil }
        switch update {
        case .strips(let strips):
            guard !strips.isEmpty else { return [] }
            let clipRects: [CGRect]
            if strips.count == 2,
               strips[0].minY == strips[1].minY, strips[0].maxY == strips[1].maxY,
               max(strips[0].minX, strips[1].minX) <= min(strips[0].maxX, strips[1].maxX) + 8 {
                clipRects = [strips[0].union(strips[1])]
            } else {
                clipRects = strips
            }
            if clipRects.count == 1 {
                c.clip(to: clipRects[0])
            } else {
                c.clip(to: clipRects)
            }
            let clip = StripClip(clipRects)
            switch self {
            case let .clipView(view?, beat, held, _, _, _):
                Self.drawClip(view, beat: beat, held: held, strip: clip, into: c)
            case let .controls(page, panel, st) where page.mode == "Arrange":
                if let data = page.arrange {
                    Self.drawArrangement(data, panel: panel, column: page.arrangementColumn,
                                         playheadLabel: page.arrangePlayheadLabel, status: st, strip: clip, into: c)
                }
            case let .controls(page, panel, st) where Self.hasStudioPlayhead(page, panel: panel):
                Self.drawStudioPlot(page, panel: panel, accent: RGB.live(st?.trackColor), status: st, strip: clip, into: c)
            case let .patternHUD(hud, 0, st):
                Self.drawPatternRuler(hud, accent: RGB.live(st?.trackColor), status: st, strip: clip, into: c)
            default:
                _ = render(into: c)
            }
            return strips.map(Self.dirty)
        case .stepCells(let indices):
            guard case let .controls(page, 0, st) = self,
                  let pads = page.pads, pads.count == 16 else { return [] }
            let lights = page.lights ?? []
            let velocities = page.velocities ?? []
            let accent = RGB.live(st?.trackColor)
            var regions = [MK3DisplayProtocol.DirtyRect]()
            for index in indices where (0..<16).contains(index) {
                let area = Self.stepCellRect(index).insetBy(dx: -1, dy: -1)
                Self.fill(area, .bg, into: c)
                Self.drawStepCell(index, pads: pads, lights: lights, velocities: velocities,
                                  stepPlayhead: page.stepPlayhead, accent: accent, into: c)
                regions.append(Self.dirty(area))
            }
            return regions
        case .patternCard:
            guard case let .patternHUD(hud, 1, st) = self else { return [] }
            let area = Self.patternPlayheadCardRect.insetBy(dx: -1, dy: -1)
            Self.fill(area, .bg, into: c)
            Self.drawPatternHUDCard(col: 3, title: "Playhead", value: hud.playheadLabel,
                                    color: st?.playing == true ? .play : .text,
                                    accent: RGB.live(st?.trackColor),
                                    touched: st?.touchedKnobs.contains(3) == true, into: c)
            return [Self.dirty(area)]
        }
    }

    private func playheadUpdate(after previous: PanelFace?) -> PlayheadUpdate? {
        guard status?.legend == nil, previous?.status?.legend == nil else { return nil }
        let regions: [Range<Int>]
        let top: Double, bottom: Double
        switch (self, previous) {
        case let (.clipView(a, beat, held, _, _, _), .clipView(b, oldBeat, oldHeld, l, ac, s)):
            guard rendersSame(as: .clipView(b, playhead: beat, heldPitches: oldHeld, softLabels: l,
                                            softActive: ac, status: s)) else { return nil }
            let isAudio = a?.audio == true
            let width = !isAudio && a?.showsRecording == true && !held.isEmpty ? 6 : 2
            let maxX = isAudio ? 462 : (width == 6 ? 476 : 475)
            regions = [beat, oldBeat].map {
                guard let column = a?.column(at: $0) else { return 0..<0 }
                return column..<min(maxX, column + width)
            }
            (top, bottom) = isAudio ? (62, 190) : (54, 242)
        case let (.controls(a, p, st), .controls(b, q, s)) where a.mode == "Arrange" && b.mode == a.mode && p == q:
            let hudOn = st?.arrangeHudActive == true
            var prior = b
            prior.arrangementColumn = a.arrangementColumn
            guard rendersSame(as: .controls(prior, panel: q, status: s)) else { return nil }
            let wide = a.arrange?.wide == true
            regions = [a.arrangementColumn, b.arrangementColumn].map { Self.arrangementPlayhead($0, panel: p, wide: wide) }
            (top, bottom) = (32, hudOn ? 214 : 244)
        case let (.controls(a, p, _), .controls(b, q, s)) where p == q && Self.hasStudioPlayhead(a, panel: p) && Self.hasStudioPlayhead(b, panel: q) && a.workspace == b.workspace:
            var prior = b
            prior.eventsColumn = a.eventsColumn
            guard rendersSame(as: .controls(prior, panel: q, status: s)) else { return nil }
            regions = [a.eventsColumn, b.eventsColumn].map { Self.eventsPlayhead($0, panel: p) }
            (top, bottom) = (66, 174)
        case let (.controls(a, 0, _), .controls(b, 0, s)) where a.mode == "Step" && b.mode == "Step":
            var prior = b
            prior.stepPlayhead = a.stepPlayhead
            guard a.pads?.count == 16, rendersSame(as: .controls(prior, panel: 0, status: s)) else { return nil }
            guard a.stepPlayhead != b.stepPlayhead else { return .stepCells([]) }
            return .stepCells([b.stepPlayhead, a.stepPlayhead].compactMap { $0 })
        case let (.patternHUD(a, 0, st), .patternHUD(b, 0, s)):
            var x = a
            x.playhead = b.playhead
            x.playheadLabel = b.playheadLabel
            guard x == b, Self.patternHUDStatusEqual(st, s, panel: 0) else { return nil }
            regions = [a.playheadColumn, b.playheadColumn].map { $0.map { $0..<($0 + 2) } ?? 0..<0 }
            (top, bottom) = (82, 182)
        case let (.patternHUD(a, 1, st), .patternHUD(b, 1, s)):
            var x = a
            x.playhead = b.playhead
            x.playheadLabel = b.playheadLabel
            guard x == b, Self.patternHUDStatusEqual(st, s, panel: 1) else { return nil }
            return a.playheadLabel == b.playheadLabel ? .strips([]) : .patternCard
        default: return nil
        }
        guard regions.first != regions.last else { return .strips([]) }
        return .strips(regions.filter { !$0.isEmpty }.map {
            Self.box(Double($0.lowerBound), top, Double($0.count), bottom - top)
        })
    }
}
