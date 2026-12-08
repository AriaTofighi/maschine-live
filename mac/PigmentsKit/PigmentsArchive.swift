import Foundation

// MARK: - Pigments state archive format (reverse-engineered from 1,819 factory NKSF files and the Live template)
//
// What the bytes are
//   Arturia Pigments' processor state is a Boost *text* archive (`22 serialization::archive 10 ...`) wrapped around a
//   custom state object. Everything is space separated; strings are length prefixed (`<byteCount> <bytes>`), so a
//   string may itself contain spaces, NULs or any other byte. The whole thing must be handled as raw bytes: the
//   binary blobs are not UTF-8.
//
// Layout (all counts are decimal text)
//   HEADER      `22 serialization::archive 10 0 7 0 7` then the preset metadata: name, bank, author, tags,
//               description, `<unix time> <len> <creator version>` (for example `1734424974 10 7.0.1.6772`) and a
//               block of `0` flags. Variable length; never edited here, copied verbatim as the "prefix".
//   COLLECTION A   `<N> 0 0 0 ` + N float entries  (a std::map<string,float>, ~1,200-3,200 entries)
//                  entry = `<keyLen> <key> <value>` where value is a bare float token printed with 8 significant
//                  digits (`0.33333334`, `-0`, `9.9999997e-05`). Entries are separated by one space; one more
//                  space follows the last. The `0 0 0` after the count is Boost's item/class bookkeeping for the
//                  first element; it is kept as an opaque separator.
//   COLLECTION B   `<M> 0 ` or `<M> 0 0 0 ` + M blob entries (a std::map<string,string>, 54-307 entries)
//                  entry = `<keyLen> <key> <blobLen> <blob bytes>`, entries separated by one space, none after the
//                  last. Blobs hold text (`Macro1_Name` 16 bytes NUL padded, `*_PresetName` 64 bytes NUL padded,
//                  `Engine1_WavetablePresetName`), fixed-size binary (`__Mapped__0` four 0xFF bytes, Function
//                  curves, `Engine1_WTOsc_Scales_Data`, MicroTuning floats), nested binary Boost archives
//                  (`Engine1_AudioSampleObject`, 290 bytes starting `\x01\x16serialization::archive`) and, in
//                  states saved by Live, a trailing XML `<rootnode><midiconfig>...<assignment controller=.. paramid=..>`
//                  MIDI-assignment block as one blob. The last entry is `__STATE__RESERVED__MODIFIED` (value `0`/`1`)
//                  in 1,530 of the factory presets and is simply the alphabetically last key in the others.
//   TRAILER     a single `\n`.
//   Both collections are sorted by key in plain byte order (std::map<std::string>), contain no duplicate keys, and
//   share no keys with each other. Counts always equal the number of entries; that is the only header to update.
//
// Why keys appear twice
//   An NKSF `PCHK` chunk is `u32 1, u32 lenState, u32 0, u32 lenController, u32 0` (20 bytes) followed by the VST3
//   component (processor) state and then the controller state. Arturia returns the same archive for both, so every
//   key appears twice in the chunk; in all 1,819 factory presets the two copies are byte identical. (The Live
//   template stores a single copy in `ProcessorState` and an empty `ControllerState`.) `fromNKSF` returns the first
//   copy. The old Python exporter copied both, concatenated, into ProcessorState; Boost ignores trailing bytes.
//
// Version dependent enums
//   Choice parameters (`Engine1_ModuleType`, `Filter1_ModuleType`, `FX1_ModuleType`) are stored as `index / (items-1)`
//   where `items` is the length of the item list *at the version that saved the preset* (header version string).
//   Pigments migrates them at load. See the enumVersions tables in catalog.json.
//
// Guarantees
//   `PigmentsArchive(data:).serialized() == data` for every factory preset (tested). Edits keep both collections
//   sorted, update the counts and blob lengths, and never touch any other byte.

/// Parsed, editable Pigments state archive. Value type; edits are copy-on-write.
public struct PigmentsArchive {
    public enum ArchiveError: Error, CustomStringConvertible {
        case notAnArchive
        case malformed(String)
        case nksf(String)

        public var description: String {
            switch self {
            case .notAnArchive: return "Not a Pigments state archive"
            case .malformed(let why): return "Malformed Pigments archive: \(why)"
            case .nksf(let why): return "NKSF: \(why)"
            }
        }
    }

    private typealias Entries = [[UInt8]: [UInt8]]

    private static let signature = Array("22 serialization::archive".utf8)

    private var prefix: [UInt8]
    private var floatSeparator: [UInt8]
    private var floats: Entries
    private var blobSeparator: [UInt8]
    private var blobs: Entries
    private var trailer: [UInt8]

    // MARK: Parsing

    public init(data: Data) throws {
        let s = [UInt8](data)
        guard s.starts(with: Self.signature) else { throw ArchiveError.notAnArchive }
        var p = 0
        while p < s.count {
            // A candidate is a digit run that starts a token, followed by " 0 ".
            if isDigit(s[p]), p == 0 || s[p - 1] == 32 {
                var q = p
                while q < s.count, isDigit(s[q]) { q += 1 }
                if q + 2 < s.count, s[q] == 32, s[q + 1] == 48, s[q + 2] == 32, let parsed = Self.parse(s, countStart: p) {
                    self = parsed
                    return
                }
                p = q
            } else {
                p += 1
            }
        }
        throw ArchiveError.malformed("could not locate the parameter collections")
    }

    private init(prefix: [UInt8], floatSeparator: [UInt8], floats: Entries, blobSeparator: [UInt8], blobs: Entries, trailer: [UInt8]) {
        self.prefix = prefix
        self.floatSeparator = floatSeparator
        self.floats = floats
        self.blobSeparator = blobSeparator
        self.blobs = blobs
        self.trailer = trailer
    }

    /// `<digits> ` -> value, advancing past the space.
    private static func readInt(_ s: [UInt8], _ q: inout Int) -> Int? {
        var v = 0
        var n = 0
        var i = q
        while i < s.count, isDigit(s[i]), n < 9 {
            v = v * 10 + Int(s[i] - 48)
            i += 1
            n += 1
        }
        guard n > 0, i < s.count, s[i] == 32 else { return nil }
        q = i + 1
        return v
    }

    private static func readZeroTokens(_ s: [UInt8], _ q: inout Int) -> [UInt8]? {
        let start = q
        while q + 1 < s.count, s[q] == 48, s[q + 1] == 32 { q += 2 }
        return q > start ? Array(s[start..<q]) : nil
    }

    private static func parse(_ s: [UInt8], countStart: Int) -> PigmentsArchive? {
        var q = countStart
        guard let floatCount = readInt(s, &q), floatCount >= 1, let floatSep = readZeroTokens(s, &q) else { return nil }
        var floats = Entries()
        guard floatCount <= s.count / 4 else { return nil }
        floats.reserveCapacity(floatCount)
        for _ in 0..<floatCount {
            guard let keyLen = readInt(s, &q), keyLen >= 1, q + keyLen < s.count, s[q + keyLen] == 32 else { return nil }
            let key = Array(s[q..<q + keyLen])
            q += keyLen + 1
            var e = q
            while e < s.count, s[e] != 32, s[e] != 10 { e += 1 }
            guard e > q, e - q <= 40, e < s.count, s[e] == 32 else { return nil }
            guard floats.updateValue(Array(s[q..<e]), forKey: key) == nil else { return nil }
            q = e + 1
        }
        guard let blobCount = readInt(s, &q), let blobSep = readZeroTokens(s, &q) else { return nil }
        var blobs = Entries()
        guard blobCount <= s.count / 4 else { return nil }
        blobs.reserveCapacity(blobCount)
        for i in 0..<blobCount {
            guard let keyLen = readInt(s, &q), keyLen >= 1, q + keyLen < s.count, s[q + keyLen] == 32 else { return nil }
            let key = Array(s[q..<q + keyLen])
            q += keyLen + 1
            guard let valueLen = readInt(s, &q), q + valueLen <= s.count else { return nil }
            guard blobs.updateValue(Array(s[q..<q + valueLen]), forKey: key) == nil else { return nil }
            q += valueLen
            if i < blobCount - 1 {
                guard q < s.count, s[q] == 32 else { return nil }
                q += 1
            }
        }
        // A real archive ends with a newline (or, for an old export, is followed by more archives); a false candidate
        // inside the header would leave the rest of the file as its "trailer".
        guard q >= s.count || s[q] == 10 else { return nil }
        return PigmentsArchive(prefix: Array(s[0..<countStart]), floatSeparator: floatSep, floats: floats,
                               blobSeparator: blobSep, blobs: blobs, trailer: Array(s[q...]))
    }

    // MARK: Serialization

    public func serialized() -> Data {
        var out = [UInt8]()
        out.reserveCapacity(prefix.count + trailer.count + floats.count * 40 + blobs.reduce(0) { $0 + $1.key.count + $1.value.count + 16 })
        out += prefix
        out += Array("\(floats.count) ".utf8)
        out += floatSeparator
        for e in floats.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }) {
            out += Array("\(e.key.count) ".utf8)
            out += e.key
            out.append(32)
            out += e.value
            out.append(32)
        }
        out += Array("\(blobs.count) ".utf8)
        out += blobSeparator
        for (i, e) in blobs.sorted(by: { $0.key.lexicographicallyPrecedes($1.key) }).enumerated() {
            out += Array("\(e.key.count) ".utf8)
            out += e.key
            out.append(32)
            out += Array("\(e.value.count) ".utf8)
            out += e.value
            if i < blobs.count - 1 { out.append(32) }
        }
        out += trailer
        return Data(out)
    }

    // MARK: Reading

    public var floatCount: Int { floats.count }
    public var blobCount: Int { blobs.count }
    public var entryCount: Int { floats.count + blobs.count }

    /// Creator version string from the header (for example `7.0.1.6772`), which selects the enum scales.
    public var version: String? { versionToken().map(\.text) }

    /// Where the `<len> <version>` token sits in the header: `<unix time> <len> <version>`; the length must match the text.
    private func versionToken() -> (range: Range<Int>, text: String)? {
        let s = prefix
        var i = 0
        while i < s.count {
            guard isDigit(s[i]), i == 0 || s[i - 1] == 32 else { i += 1; continue }
            var q = i
            while q < s.count, isDigit(s[q]) { q += 1 }
            let digits = q - i
            if (9...10).contains(digits), q < s.count, s[q] == 32 {
                var r = q + 1
                if let len = Self.readInt(s, &r), (5...16).contains(len), r + len < s.count, s[r + len] == 32 {
                    let text = String(decoding: s[r..<r + len], as: UTF8.self)
                    let parts = text.split(separator: ".")
                    if parts.count == 4, parts.allSatisfy({ Int($0) != nil }) { return ((q + 1)..<(r + len), text) }
                }
            }
            i = q
        }
        return nil
    }

    /// Replaces the creator version in the header (and its length). Only the version token changes: the rest of the
    /// header has the same layout in every saving version (`10 0 7 0 7` class versions since 0.9). False when the header
    /// has no version or `newVersion` is not four dot-separated numbers.
    @discardableResult
    public mutating func setVersion(_ newVersion: String) -> Bool {
        let parts = newVersion.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({ !$0.isEmpty && Int($0) != nil }), let token = versionToken() else { return false }
        prefix.replaceSubrange(token.range, with: Array("\(newVersion.utf8.count) \(newVersion)".utf8))
        return true
    }

    public var versionNumbers: [Int]? { version.map { $0.split(separator: ".").compactMap { Int($0) } } }

    public func contains(_ key: String) -> Bool {
        let k = Array(key.utf8)
        return floats[k] != nil || blobs[k] != nil
    }

    /// The float token (`0.25`) or the blob decoded as UTF-8 up to its first NUL.
    public func value(_ key: String) -> String? {
        let k = Array(key.utf8)
        if let bytes = floats[k] { return String(decoding: bytes, as: UTF8.self) }
        if let bytes = blobs[k] { return Self.text(bytes) }
        return nil
    }

    public func double(_ key: String) -> Double? {
        let k = Array(key.utf8)
        if let bytes = floats[k] { return Double(String(decoding: bytes, as: UTF8.self)) }
        return nil
    }

    /// Raw blob (collection B) for `key`.
    public func blob(_ key: String) -> Data? {
        blobs[Array(key.utf8)].map { Data($0) }
    }

    public func isBlob(_ key: String) -> Bool { blobs[Array(key.utf8)] != nil }

    /// All keys (both collections) with the prefix, in byte order.
    public func keys(prefix: String = "") -> [String] {
        let p = Array(prefix.utf8)
        let a = floats.lazy.filter { $0.key.starts(with: p) }.map(\.key)
        let b = blobs.lazy.filter { $0.key.starts(with: p) }.map(\.key)
        return (Array(a) + Array(b)).sorted { $0.lexicographicallyPrecedes($1) }.map { String(decoding: $0, as: UTF8.self) }
    }

    private static func text(_ bytes: [UInt8]) -> String? {
        let end = bytes.firstIndex(of: 0) ?? bytes.count
        return String(bytes: bytes[0..<end], encoding: .utf8)
    }

    // MARK: Editing

    /// Formats a value the way Boost prints a `float`: 8 significant digits, shortest `%g` form.
    public static func floatToken(_ v: Double) -> String {
        let f = Float(v)
        guard f.isFinite else { return "0" }
        return String(format: "%.8g", Double(f))
    }

    /// Updates a float entry's token, or a blob's text (keeping a fixed NUL padded width when the text fits).
    /// Inserts the key when it does not exist yet.
    public mutating func set(_ key: String, _ value: String) {
        let k = Array(key.utf8)
        if floats[k] != nil {
            floats[k] = Array(value.utf8)
        } else if let old = blobs[k] {
            var bytes = Array(value.utf8)
            if old.last == 0, bytes.count < old.count { bytes += [UInt8](repeating: 0, count: old.count - bytes.count) }
            blobs[k] = bytes
        } else {
            insert(key: key, value: value)
        }
    }

    public mutating func setDouble(_ key: String, _ v: Double) {
        set(key, Self.floatToken(v))
    }

    public mutating func setBlob(_ key: String, _ data: Data) {
        let k = Array(key.utf8)
        floats.removeValue(forKey: k)
        blobs[k] = Array(data)
    }

    /// Adds `key`. A value that is a plain number goes into the float collection, anything else becomes a blob.
    /// An existing key is updated instead.
    public mutating func insert(key: String, value: String) {
        let k = Array(key.utf8)
        if floats[k] != nil || blobs[k] != nil {
            set(key, value)
            return
        }
        let numeric = !value.isEmpty && !value.contains(" ") && Double(value) != nil
        if numeric {
            floats[k] = Array(value.utf8)
        } else {
            blobs[k] = Array(value.utf8)
        }
    }

    @discardableResult
    public mutating func remove(key: String) -> Bool {
        let k = Array(key.utf8)
        return floats.removeValue(forKey: k) != nil || blobs.removeValue(forKey: k) != nil
    }
}

@inline(__always) private func isDigit(_ b: UInt8) -> Bool { b >= 48 && b <= 57 }
