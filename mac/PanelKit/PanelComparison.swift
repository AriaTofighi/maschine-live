import PadKit

extension PanelFace {
    // MARK: - Dirty Equality & Partial Region Helpers

    /// Overlays drawn on top of any face: a held modifier's button menu and the SHIFT legend.
    static func chromeEqual(_ a: StatusContext?, _ b: StatusContext?) -> Bool {
        a?.buttonMenu == b?.buttonMenu && a?.legend == b?.legend
    }

    var status: StatusContext? {
        switch self {
        case .takeCue, .waiting, .marker: return nil
        case let .track(_, _, s), let .transport(_, _, s), let .controls(_, _, s), let .browser(_, _, _, s),
             let .pigmentsBrowser(_, _, _, s), let .drums(_, _, s), let .velocities(_, _, _, s), let .pigmentsEditor(_, _, s),
             let .patternHUD(_, _, s): return s
        case let .clipView(_, _, _, _, _, s), let .drumDetail(_, _, _, _, _, _, s): return s
        }
    }

    /// Which display this face is drawn on: 0 is the left one.
    var panel: Int {
        switch self {
        case .track, .drums, .waiting: return 0
        case .takeCue, .transport, .drumDetail, .velocities, .clipView: return 1
        case let .controls(_, panel, _), let .pigmentsEditor(_, panel, _), let .patternHUD(_, panel, _): return panel
        case let .browser(_, detail, _, _), let .pigmentsBrowser(_, detail, _, _): return detail ? 1 : 0
        case let .marker(panel, _): return panel
        }
    }

    static func statusEqualForPanel(_ a: StatusContext?, _ b: StatusContext?, panel: Int,
                                    firstKnobs: Bool = false) -> Bool {
        guard var a, var b else { return a == b }
        // Narrow Arrange can switch the left HUD to the second bank when any of knobs 5–8 is touched.
        if !a.arrangeHudActive && !b.arrangeHudActive {
            let start = firstKnobs ? 0 : panel * 4
            let range = start..<(start + 4)
            a.touchedKnobs = a.touchedKnobs.filter(range.contains)
            b.touchedKnobs = b.touchedKnobs.filter(range.contains)
        }
        // The transport status line lives on the right. Playing and recording also tint left playheads.
        if panel == 0 {
            a.toast = b.toast
            a.recordLabel = b.recordLabel
            a.tempo = b.tempo
            a.metronome = b.metronome
            a.autoArm = b.autoArm
            a.deviceLocked = b.deviceLocked
            a.stripMode = b.stripMode
            a.arranger = b.arranger
            a.layering = b.layering
            a.punchIn = b.punchIn
            a.punchOut = b.punchOut
            a.backToArranger = b.backToArranger
            a.canCaptureMidi = b.canCaptureMidi
            a.canMakePlayable = b.canMakePlayable
            a.knobScope = b.knobScope
            a.drumClipAvailable = b.drumClipAvailable
        }
        return a == b
    }

    static func effectiveSelection(_ layout: DrumLayout, override: Int?) -> Int? {
        if let override, layout.pads.indices.contains(override) { return override }
        return layout.pads.firstIndex(where: \.selected)
    }

    static func drumsContentEqual(_ a: DrumLayout, _ b: DrumLayout) -> Bool {
        guard a.target == b.target, a.layoutTrack == b.layoutTrack, a.pads.count == b.pads.count else { return false }
        for (lhs, rhs) in zip(a.pads.prefix(16), b.pads.prefix(16)) {
            if lhs.note != rhs.note || lhs.name != rhs.name || lhs.occupied != rhs.occupied ||
               lhs.muted != rhs.muted || lhs.solo != rhs.solo {
                return false
            }
        }
        return true
    }

    public func rendersSame(as previous: PanelFace?) -> Bool {
        if case let .controls(a, panel, stA) = self, case let .controls(b, oldPanel, stB) = previous,
           panel == oldPanel {
            guard Self.statusEqualForPanel(stA, stB, panel: panel, firstKnobs: a.pageMode == .step) else { return false }
            let hud = stA?.arrangeHudActive == true
            if a.pageMode == .arrange {
                guard a.arrange?.rendersContent(as: b.arrange, includeKnobs: hud) ?? (b.arrange == nil),
                      Self.arrangementPlayhead(a.arrangementColumn, panel: panel, wide: a.arrange?.wide == true) ==
                      Self.arrangementPlayhead(b.arrangementColumn, panel: panel, wide: b.arrange?.wide == true) else { return false }
            }
            if Self.hasStudioPlayhead(a, panel: panel),
               Self.eventsPlayhead(a.eventsColumn, panel: panel) != Self.eventsPlayhead(b.eventsColumn, panel: panel) {
                return false
            }
            return a.panelContent(panel, hud: hud) == b.panelContent(panel, hud: hud)
        }
        if case let .drums(a, selA, stA) = self, case let .drums(b, selB, stB) = previous {
            return Self.effectiveSelection(a, override: selA) == Self.effectiveSelection(b, override: selB) &&
                Self.drumsContentEqual(a, b) && stA?.noteRepeat == stB?.noteRepeat && Self.chromeEqual(stA, stB)
        }
        if case let .patternHUD(a, panel, st) = self, case let .patternHUD(b, oldPanel, s) = previous, panel == oldPanel {
            // The left display draws the playhead on the ruler; the right one only names its bar and beat.
            guard Self.patternHUDStatusEqual(st, s, panel: panel) else { return false }
            var x = a
            x.playhead = b.playhead
            if panel == 0 { x.playheadLabel = b.playheadLabel }
            return x == b && (panel == 1 || a.playheadColumn == b.playheadColumn)
        }
        if case let .clipView(a, beat, held, labels, active, st) = self,
           case let .clipView(b, oldBeat, oldHeld, l, ac, s) = previous {
            return (a?.rendersContent(as: b) ?? (b == nil)) && a?.column(at: beat) == b?.column(at: oldBeat) &&
                (a?.showsRecording != true || held == oldHeld) && labels == l && active == ac &&
                Self.statusEqualForPanel(st, s, panel: 1)
        }
        return self == previous
    }
}
