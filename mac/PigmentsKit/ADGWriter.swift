import Foundation

/// Writes the Live Instrument Rack `.adg` that wraps one Pigments VST3 state. It starts from the unmodified
/// `MK3 Pigments.adg` template (an Instrument Rack with one chain holding the plug-in) and patches it as text, so every
/// byte it does not touch is exactly what Live wrote:
///
/// - `ProcessorState` / `ControllerState`: the archive as upper-case hex
/// - `Vst3Preset/ParameterSettings`: one `PluginParameterSettings` per window parameter (`Index` = position, so Live's
///   `device.parameters[position + 1]`), `MacroControlIndex = -1`, with `StoredAllParameters = true` (Live ignores
///   `Default.appc` for an `.adg` and reads these)
/// - chain Mixer Volume: unity gain, no MIDI mapping
/// - Rack macros hidden and unmapped, the plug-in shown directly in the chain
/// - the chain name (`InstrumentBranchPreset/Name`): `Pigments · <id>`, which is how the host finds the state again
public enum ADGWriter {
    public enum ADGError: Error, CustomStringConvertible {
        case templateMissing(String)
        case noCatalog

        public var description: String {
            switch self {
            case .templateMissing(let what): return "Template .adg has no \(what)"
            case .noCatalog: return "No Pigments catalog available for the default window"
            }
        }
    }

    /// Decodes the hex `ProcessorState` out of a gzip Rack.
    public static func archive(fromADG url: URL) throws -> Data {
        let xml = try Gzip.decompress(Data(contentsOf: url))
        guard let open = xml.range(of: Data("<ProcessorState>".utf8)),
              let close = xml.range(of: Data("</ProcessorState>".utf8), in: open.upperBound..<xml.endIndex) else {
            throw ADGError.templateMissing("ProcessorState")
        }
        var out = [UInt8]()
        out.reserveCapacity((close.lowerBound - open.upperBound) / 2)
        var high: UInt8?
        for b in xml[open.upperBound..<close.lowerBound] {
            let v: UInt8
            switch b {
            case 48...57: v = b - 48
            case 65...70: v = b - 55
            case 97...102: v = b - 87
            default: continue
            }
            if let h = high { out.append(h << 4 | v); high = nil } else { high = v }
        }
        guard !out.isEmpty else { throw ADGError.templateMissing("ProcessorState") }
        return Data(out)
    }

    /// A gunzipped template, reusable across many writes.
    public struct Template {
        let xml: Data
        public init(gzipped: Data) throws { xml = try Gzip.decompress(gzipped) }
    }

    /// Returns the gzip-compressed `.adg`.
    public static func write(template: Data, archive: Data, window: PigmentsWindow?, id: String, macroNames: [String],
                             catalog: PigmentsCatalog? = nil) throws -> Data {
        try write(template: Template(gzipped: template), archive: archive, window: window, id: id, macroNames: macroNames, catalog: catalog)
    }

    public static func write(template: Template, archive: Data, window: PigmentsWindow?, id: String, macroNames: [String],
                             catalog: PigmentsCatalog? = nil) throws -> Data {
        try Gzip.compress(xml(template: template, archive: archive, window: window, id: id, macroNames: macroNames, catalog: catalog))
    }

    /// The patched XML before compression (what tests inspect).
    public static func xml(template: Template, archive: Data, window: PigmentsWindow?, id: String, macroNames: [String],
                           catalog: PigmentsCatalog? = nil) throws -> Data {
        // The host owns the macro labels; the Rack's own macros stay hidden and unmapped, so nothing here uses them.
        _ = macroNames
        let resolved: PigmentsWindow
        if let window {
            resolved = window
        } else if let catalog = catalog ?? PigmentsCatalog.bundled() {
            resolved = WindowCompiler.defaultWindow(catalog: catalog)
        } else {
            throw ADGError.noCatalog
        }

        var x = XMLBytes(template.xml)

        // 1. Chain Mixer Volume: unity gain, no MIDI/macro mapping.
        guard let mixer = x.range(of: "<MixerPreset>", to: "</MixerPreset>", from: 0),
              let volume = x.range(of: "<Volume>", to: "</Volume>", from: mixer.lowerBound) else { throw ADGError.templateMissing("MixerPreset/Volume") }
        if let keyMidi = x.range(of: "<KeyMidi>", to: "</KeyMidi>", from: volume.lowerBound), keyMidi.upperBound <= volume.upperBound {
            x.removeLine(keyMidi)
        }
        guard let volume2 = x.range(of: "<Volume>", to: "</Volume>", from: mixer.lowerBound) else { throw ADGError.templateMissing("MixerPreset/Volume") }
        _ = x.setValueAttribute(after: "<Manual Value=\"", within: volume2, to: "1")

        // 2. Hide Rack macros, show the plug-in, unmap macros.
        _ = x.setValueAttribute(element: "AreMacroControlsVisible", to: "false")
        _ = x.setValueAttribute(element: "AreDevicesVisible", to: "true")
        for i in 0..<16 {
            if let mc = x.range(of: "<MacroControls.\(i)>", to: "</MacroControls.\(i)>", from: 0) {
                _ = x.setValueAttribute(after: "<Manual Value=\"", within: mc, to: "0")
            }
        }
        guard x.setValueAttribute(element: "StoredAllParameters", to: "true") else { throw ADGError.templateMissing("StoredAllParameters") }

        // 3. ParameterSettings for the window.
        guard let settings = x.range(of: "<ParameterSettings>", to: "</ParameterSettings>", from: 0) else { throw ADGError.templateMissing("ParameterSettings") }
        x.replace(innerOf: settings, with: parameterSettings(for: resolved))

        // 4. State.
        let hex = hexString(archive)
        for tag in ["ProcessorState", "ControllerState"] {
            guard let state = x.range(of: "<\(tag)>", to: "</\(tag)>", from: 0) else { throw ADGError.templateMissing(tag) }
            x.replace(innerOf: state, with: hex)
        }

        // 5. Chain name carries the id.
        guard let branch = x.find("<InstrumentBranchPreset ", from: 0),
              x.setValueAttribute(after: "<Name Value=\"", from: branch, to: escape(PigmentsID.chainName(id: id))) else {
            throw ADGError.templateMissing("InstrumentBranchPreset/Name")
        }
        return Data(x.bytes)
    }

    static func parameterSettings(for window: PigmentsWindow) -> String {
        var out = ""
        out.reserveCapacity(window.params.count * 420)
        for (i, p) in window.params.enumerated() {
            out += "<PluginParameterSettings Id=\"\(i)\"><Index Value=\"\(i)\" /><VisualIndex Value=\"\(i)\" /><ParameterId Value=\"\(p.id)\" />"
            out += "<Type Value=\"PluginFloatParameter\" /><MacroControlIndex Value=\"-1\" />"
            out += "<MidiControllerRange><MidiControllerRange Id=\"0\"><Min Value=\"0\" /><Max Value=\"1\" /></MidiControllerRange></MidiControllerRange>"
            out += "<LomId Value=\"0\" /></PluginParameterSettings>"
        }
        return out
    }

    private static func hexString(_ data: Data) -> String {
        let digits = Array("0123456789ABCDEF".utf8)
        var out = [UInt8]()
        out.reserveCapacity(data.count * 2)
        for b in data {
            out.append(digits[Int(b >> 4)])
            out.append(digits[Int(b & 15)])
        }
        return String(decoding: out, as: UTF8.self)
    }

    private static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}

/// Byte-level text patching, so a 700 KB document is never decoded and re-encoded.
private struct XMLBytes {
    var bytes: Data

    init(_ bytes: Data) { self.bytes = bytes }

    func find(_ needle: String, from: Int, to: Int? = nil) -> Int? {
        let end = min(to ?? bytes.endIndex, bytes.endIndex)
        guard from >= 0, from <= end else { return nil }
        return bytes.range(of: Data(needle.utf8), in: from..<end)?.lowerBound
    }

    /// `[start of open, end of close)`.
    func range(of open: String, to close: String, from: Int) -> Range<Int>? {
        guard let s = find(open, from: from), let e = find(close, from: s + open.utf8.count) else { return nil }
        return s..<(e + close.utf8.count)
    }

    mutating func replace(innerOf r: Range<Int>, with text: String) {
        // r covers `<Tag>...</Tag>`: keep both tags.
        guard let openEnd = find(">", from: r.lowerBound) else { return }
        let closeStart = lastIndex(of: "<", before: r.upperBound) ?? r.upperBound
        bytes.replaceSubrange((openEnd + 1)..<closeStart, with: Array(text.utf8))
    }

    private func lastIndex(of byte: Character, before end: Int) -> Int? {
        let b = byte.asciiValue!
        var i = end - 1
        while i >= 0 { if bytes[i] == b { return i }; i -= 1 }
        return nil
    }

    /// Removes a whole element and the whitespace/newline in front of it.
    mutating func removeLine(_ r: Range<Int>) {
        var start = r.lowerBound
        while start > 0, bytes[start - 1] == 32 || bytes[start - 1] == 9 { start -= 1 }
        if start > 0, bytes[start - 1] == 10 { start -= 1 }
        bytes.removeSubrange(start..<r.upperBound)
    }

    /// Replaces the text between `marker` and the next `"`.
    mutating func setValueAttribute(after marker: String, within r: Range<Int>, to value: String) -> Bool {
        setValueAttribute(after: marker, from: r.lowerBound, to: value, limit: r.upperBound)
    }

    mutating func setValueAttribute(after marker: String, from: Int, to value: String, limit: Int? = nil) -> Bool {
        guard let m = find(marker, from: from, to: limit) else { return false }
        let start = m + marker.utf8.count
        var end = start
        while end < bytes.count, bytes[end] != 34 { end += 1 }
        bytes.replaceSubrange(start..<end, with: Array(value.utf8))
        return true
    }

    mutating func setValueAttribute(element: String, to value: String) -> Bool {
        setValueAttribute(after: "<\(element) Value=\"", from: 0, to: value)
    }
}
