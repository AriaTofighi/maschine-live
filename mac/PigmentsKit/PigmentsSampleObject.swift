import Foundation

/// The sample a Sample engine slot plays: `Engine<n>_GranularAudioSampleObject<slot>` (and the older
/// `Engine<n>_AudioSampleObject`). Each is a nested binary Boost archive of a fixed layout:
///
///     01 16 "serialization::archive" 01 0A 00 00 00   29-byte header
///     <path, NUL padded to 256 bytes>                 relative to /Library/Arturia/Samples/Pigments (`Factory/...`)
///     01 <path length> 00 00                          4-byte trailer
///
/// An empty slot is 290 bytes of a different shape (ending `FF 01 FF 01`) and is never written here. The layout was
/// checked byte for byte against all 3,588 filled sample objects in the 1,819 factory presets (650 distinct paths).
public enum PigmentsSampleObject {
    public static let sampleRoot = URL(fileURLWithPath: "/Library/Arturia/Samples/Pigments")
    static let header: [UInt8] = [0x01, 0x16] + Array("serialization::archive".utf8) + [0x01, 0x0A, 0x00, 0x00, 0x00]
    static let pathField = 256

    /// The object for `path` (relative to `sampleRoot`). Nil for an empty path or one that does not fit (255 bytes).
    public static func blob(path: String) -> Data? {
        let bytes = Array(path.utf8)
        guard !bytes.isEmpty, bytes.count < 256, !bytes.contains(0) else { return nil }
        return Data(header + bytes + [UInt8](repeating: 0, count: pathField - bytes.count) + [0x01, UInt8(bytes.count), 0x00, 0x00])
    }

    /// The path a filled object points at; nil for an empty slot or an unknown layout.
    public static func path(blob: Data) -> String? {
        let b = [UInt8](blob)
        guard b.count == header.count + pathField + 4, Array(b.prefix(header.count)) == header else { return nil }
        let field = b[header.count..<header.count + pathField]
        let end = field.firstIndex(of: 0) ?? field.endIndex
        guard end > field.startIndex, Int(b[header.count + pathField + 1]) == end - field.startIndex else { return nil }
        return String(bytes: field[field.startIndex..<end], encoding: .utf8)
    }
}
