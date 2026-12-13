import CoreGraphics
import Foundation

extension PanelFace {
    // MARK: - Live Places Browser

    private static func drawList(_ rows: [(String, String, Bool)], into c: CGContext) {
        for (i, row) in rows.prefix(8).enumerated() {
            let top = CGFloat(62 + i * 22)
            if row.2 { fill(box(4, top, 472, 21), .high, radius: 5, into: c) }
            let trailing = row.1.isEmpty ? 0 : text(row.1, 462, top + 15, size: 13, weight: .medium,
                                                    color: .tertiary, width: 120, align: .right, into: c) + 12
            text(row.0, 14, top + 15, size: 15, weight: row.2 ? .semibold : .medium,
                 color: row.2 ? .text : .secondary, width: 448 - trailing, into: c)
        }
    }

    static func drawWaveform(_ waveform: Waveform, top: CGFloat, height: CGFloat, into c: CGContext) {
        let mid = H - (top + height / 2)
        c.setFillColor(red: RGB.secondary.r, green: RGB.secondary.g, blue: RGB.secondary.b, alpha: 1)
        for (i, peak) in waveform.peaks.prefix(96).enumerated() {
            let h = max(2, CGFloat(min(1, peak)) * (height - 16))
            c.fill(CGRect(x: 20 + CGFloat(i) * 4.6, y: mid - h / 2, width: 2.6, height: h))
        }
    }

    func renderPlacesBrowser(page: ControlPage, detail: Bool, waveform: Waveform?, status: StatusContext?, into c: CGContext) {
        // Browser owns its buttons even while Note Repeat is latched.
        Self.drawSoftKeys(page.softLabels ?? [], active: Set(page.softActive ?? []), panel: detail ? 1 : 0, into: c)
        if detail {
            Self.drawTitle(page.title ?? "", detail: waveform.map { String(format: "%.2f s", $0.seconds) } ?? "", into: c)
            Self.fill(Self.box(4, 64, 472, 120), .surface, radius: 8, into: c)
            if let waveform {
                Self.drawWaveform(waveform, top: 64, height: 120, into: c)
            } else {
                let note = page.localFile != nil ? "Reading audio…" : (page.preview ?? "")
                Self.text(note, 240, 130, size: 14, weight: .medium, color: .tertiary, width: 440, align: .center, into: c)
            }
            Self.text(page.footer ?? "", 12, 210, size: 13, weight: .medium, color: .secondary, into: c)
            if waveform != nil || page.localFile == nil, let preview = page.preview, !preview.isEmpty {
                Self.text(preview, 12, 232, size: 13, weight: .medium, color: .tertiary, into: c)
            }
        } else {
            Self.drawTitle(page.location ?? "Browser", detail: page.subtitle ?? "", into: c)
            Self.drawList((page.rows ?? []).map { ($0.label, $0.value == "Folder" ? "›" : "", $0.selected == true) }, into: c)
        }
        Self.drawStatus(status, panel: detail ? 1 : 0, into: c)
    }

    // MARK: - Pigments NKS Browser

    func renderPigmentsBrowser(view: PigmentsBrowserView, detail: Bool, waveform: Waveform?, status: StatusContext?, into c: CGContext) {
        if !detail {
            Self.drawButtons(["Places", view.typeFilter, view.charFilter, view.bankFilter], active: [], into: c)
            let count = view.totalCount > 0
                ? "\((view.selectedIndex + 1).formatted()) of \(view.totalCount.formatted())" : ""
            let title = (status?.trackName.isEmpty == false) ? "Pigments → \(status!.trackName)" : "Pigments"
            Self.drawTitle(title, detail: count, into: c)
            if view.rows.isEmpty {
                Self.text(view.presetName, 240, 150, size: 15, weight: .medium, color: .secondary, align: .center, into: c)
            }
            Self.drawList(view.rows.map { ($0.name, $0.subtitle, $0.selected) }, into: c)
            Self.drawStatus(status, panel: 0, into: c)
            return
        }
        Self.drawButtons(["Preview", "Auto-preview", "Stop", view.canLoad ? "Load" : ""],
                         active: view.autoPreview ? [1] : [], into: c)
        Self.text(view.presetName, 12, 60, size: 24, weight: .bold, into: c)
        let tags = (view.types + view.characters).joined(separator: ", ")
        let byline = [view.author, view.bank, tags].filter { !$0.isEmpty }.joined(separator: "  ·  ")
        Self.text(byline, 12, 82, size: 13, weight: .medium, color: .secondary, into: c)
        if let waveform {
            Self.fill(Self.box(4, 94, 472, 76), .surface, radius: 8, into: c)
            Self.drawWaveform(waveform, top: 94, height: 76, into: c)
        } else if !view.comment.isEmpty {
            for (i, line) in Self.wrap(view.comment, width: 456, size: 14, weight: .medium).prefix(3).enumerated() {
                Self.text(line, 12, 116 + CGFloat(i) * 20, size: 14, weight: .medium, color: .secondary, width: 456, into: c)
            }
        }
        if !view.macroNames.isEmpty {
            Self.text("Macros", 12, 188, size: 13, weight: .medium, color: .secondary, into: c)
            for (i, name) in view.macroNames.prefix(4).enumerated() {
                Self.text(name, CGFloat(12 + i * 117), 208, size: 14, weight: .semibold, width: 110, into: c)
            }
        }
        Self.text(view.status, 12, 238, size: 13, weight: .medium, color: .tertiary, into: c)
        Self.drawStatus(status, panel: 1, into: c)
    }
}
