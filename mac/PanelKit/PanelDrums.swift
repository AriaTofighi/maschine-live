import CoreGraphics
import MK3Kit
import PadKit

extension PanelFace {
    // MARK: - Drums

    private static func drumPadRect(_ index: Int) -> CGRect {
        box(CGFloat((index % 4) * 120 + 4), CGFloat(34 + (3 - index / 4) * 53), 112, 48)
    }

    static func noteName(_ note: UInt8) -> String {
        ["C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B"][Int(note) % 12] + String(Int(note) / 12 - 2)
    }

    static func drawDrumPad(_ index: Int, _ pad: DrumLayout.Pad, selected: Bool, into c: CGContext) {
        let r = drumPadRect(index)
        fill(r.insetBy(dx: -1, dy: -1), .bg, into: c)
        fill(r, selected ? .text : pad.occupied ? .raised : .surface, radius: 6, into: c)
        let top = H - r.maxY
        let name: RGB = selected ? .bg : pad.occupied ? (pad.muted ? .tertiary : .text) : .tertiary
        text(pad.occupied ? pad.name : "Empty", r.minX + 10, top + 22, size: 15,
             weight: pad.occupied ? .semibold : .medium, color: name, width: 92, into: c)
        // The grid reads as names: the note only helps while building a kit, so only empty pads show it.
        if !pad.occupied {
            text(noteName(pad.note), r.minX + 10, top + 39, size: 11.5, weight: .medium,
                 color: selected ? .onLight : .tertiary, width: 60, into: c)
        }
        let flag = pad.solo ? ("Solo", RGB.solo) : pad.muted ? ("Muted", RGB.mute) : nil
        if let flag {
            text(flag.0, r.minX + 10, top + 39, size: 11.5, weight: .semibold, color: flag.1, width: 92, into: c)
        }
    }

    private static let drumButtons = ["Undo", "Redo", "Capture", "Quantize"]

    func renderDrumSelectionChanges(after previous: PanelFace?, into canvas: CGContext) -> [MK3DisplayProtocol.DirtyRect]? {
        guard case let .drums(layout, sel, st) = self,
              case let .drums(oldLayout, oldSel, oldSt) = previous,
              st?.noteRepeat == oldSt?.noteRepeat, Self.chromeEqual(st, oldSt),
              Self.drumsContentEqual(layout, oldLayout) else { return nil }
        let oldIndex = Self.effectiveSelection(oldLayout, override: oldSel)
        let newIndex = Self.effectiveSelection(layout, override: sel)
        guard oldIndex != newIndex else { return [] }
        var regions = [MK3DisplayProtocol.DirtyRect]()
        for (index, selected) in [(oldIndex, false), (newIndex, true)] {
            guard let index, index < 16, layout.pads.indices.contains(index) else { continue }
            Self.drawDrumPad(index, layout.pads[index], selected: selected, into: canvas)
            regions.append(Self.dirty(Self.drumPadRect(index).insetBy(dx: -1, dy: -1)))
        }
        return regions
    }

    private static let drumHeaderBand = box(0, 30, 480, 86) // stops above the divider at 118

    static func drawDrumHeader(_ pad: DrumLayout.Pad?, into c: CGContext) {
        if let pad {
            text(noteName(pad.note) + " · \(pad.note)", 12, 52, size: 13, weight: .medium, color: .secondary, into: c)
            text(pad.occupied ? pad.name : "Empty pad", 12, 96, size: 36, weight: .bold, color: pad.occupied ? .text : .secondary, into: c)
        } else {
            text("No pad selected", 12, 96, size: 36, weight: .bold, color: .secondary, into: c)
        }
    }

    func renderDrumDetailChanges(after previous: PanelFace?, into canvas: CGContext) -> Range<Int>? {
        guard case let .drumDetail(pad, editTrack, tempo, playing, volume, recordTarget, status) = self,
              case let .drumDetail(oldPad, oldEditTrack, oldTempo, oldPlaying, oldVolume, oldRecordTarget, oldStatus) = previous,
              editTrack == oldEditTrack, tempo == oldTempo, playing == oldPlaying, volume == oldVolume,
              recordTarget == oldRecordTarget, status == oldStatus else { return nil }
        guard pad != oldPad else { return 0..<0 }
        Self.fill(Self.drumHeaderBand, .bg, into: canvas)
        Self.drawDrumHeader(pad, into: canvas)
        return Self.dirty(Self.drumHeaderBand).y
    }
}

extension PanelFace {
    /// Drum mode: D1–D4 run Undo, Redo, Capture and Quantize, and D8 offers Make playable when the
    /// selected track isn't receiving the pads. Note Repeat takes over both rows while on.
    static func drawDrumModeButtons(_ status: StatusContext?, panel: Int, into c: CGContext) {
        let scope = status?.knobScope ?? ""
        let labels = drumButtons + [scope.isEmpty ? "" : "Knobs: " + scope,
                                    status?.drumClipAvailable == true ? "Clip" : "", "",
                                    status?.canMakePlayable == true ? "Make playable" : ""]
        drawSoftKeys(labels, active: [], panel: panel, repeatState: status?.noteRepeat, into: c)
    }
}
