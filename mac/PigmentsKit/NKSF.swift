import Foundation

/// A Native Instruments NKSF preset file: RIFF `NIKS` with an `NISI` MessagePack summary and a `PCHK` plug-in state chunk.
/// `PCHK` = `u32 1, u32 lenA, u32 0, u32 lenB, u32 0` then the processor state (`lenA` bytes) and the controller state
/// (`lenB` bytes). Arturia writes the same archive in both.
public struct NKSFFile {
    public let name: String
    public let author: String
    public let types: [String]
    public let bankchain: [String]
    public let characters: [String]
    public let comment: String
    /// First (processor) state, one Boost archive terminated by `\n`.
    public let archiveData: Data

    public init(url: URL) throws {
        try self.init(data: Data(contentsOf: url), fallbackName: url.deletingPathExtension().lastPathComponent)
    }

    public init(data: Data, fallbackName: String = "Preset") throws {
        let b = [UInt8](data)
        guard b.count > 12, Array(b[0..<4]) == Array("RIFF".utf8), Array(b[8..<12]) == Array("NIKS".utf8) else {
            throw PigmentsArchive.ArchiveError.nksf("not an NKSF file")
        }
        var info: [String: Any] = [:]
        var archive: Data?
        var pos = 12
        while pos + 8 <= b.count {
            let id = String(decoding: b[pos..<pos + 4], as: UTF8.self)
            let size = Int(b[pos + 4]) | Int(b[pos + 5]) << 8 | Int(b[pos + 6]) << 16 | Int(b[pos + 7]) << 24
            let start = pos + 8
            let end = min(b.count, start + size)
            if id == "NISI", end > start + 4 {
                var cursor = start + 4
                if let dict = MessagePack.decode(b, &cursor, limit: end) as? [String: Any] { info = dict }
            } else if id == "PCHK", end > start {
                archive = Self.firstState(Array(b[start..<end]))
            }
            pos = start + size + (size & 1)
        }
        guard let archive else { throw PigmentsArchive.ArchiveError.nksf("no Pigments state chunk") }
        archiveData = archive
        let n = (info["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        name = n.isEmpty ? fallbackName : n
        author = info["author"] as? String ?? ""
        types = Self.tags(info["types"])
        characters = Self.tags(info["characters"] ?? info["modes"])
        bankchain = (info["bankchain"] as? [Any])?.compactMap { $0 as? String } ?? []
        comment = info["comment"] as? String ?? ""
    }

    private static func firstState(_ chunk: [UInt8]) -> Data? {
        let marker = Array("22 serialization::archive".utf8)
        func u32(_ o: Int) -> Int { Int(chunk[o]) | Int(chunk[o + 1]) << 8 | Int(chunk[o + 2]) << 16 | Int(chunk[o + 3]) << 24 }
        if chunk.count > 20, u32(0) == 1 {
            let len = u32(4)
            if len > 0, 20 + len <= chunk.count, chunk[20...].starts(with: marker) { return Data(chunk[20..<20 + len]) }
        }
        // Unknown wrapper: find the first archive and stop at a second one.
        let data = Data(chunk), signature = Data(marker)
        guard let first = data.range(of: signature) else { return nil }
        let second = data.range(of: signature, in: first.upperBound..<data.endIndex)
        return Data(data[first.lowerBound..<(second?.lowerBound ?? data.endIndex)])
    }

    public var macroNames: [String] {
        let slice = archiveData
        var names = ["Macro 1", "Macro 2", "Macro 3", "Macro 4"]
        for m in 1...4 {
            let key = Data("Macro\(m)_Name ".utf8)
            guard let range = slice.range(of: key) else { continue }
            // Format: "Macro1_Name 16 Timbre\0\0..."
            var p = range.upperBound
            while p < slice.endIndex && slice[p] != 0x20 { p += 1 } // skip length digits
            if p < slice.endIndex { p += 1 }
            let textStart = p
            let limit = min(slice.endIndex, textStart + 24)
            while p < limit && slice[p] >= 0x20 && slice[p] < 0x7F { p += 1 }
            if p > textStart, let label = String(data: slice[textStart..<p], encoding: .utf8)?.trimmingCharacters(in: .whitespaces), !label.isEmpty {
                names[m - 1] = label
            }
        }
        return names
    }

    private static func tags(_ raw: Any?) -> [String] {
        guard let list = raw as? [Any] else { return [] }
        return list.compactMap { item in
            if let s = item as? String, !s.isEmpty { return s }
            if let nested = item as? [Any], let s = nested.first as? String, !s.isEmpty { return s }
            return nil
        }
    }
}

extension PigmentsArchive {
    /// Reads the first state of an NKSF preset.
    public static func fromNKSF(url: URL) throws -> PigmentsArchive {
        try PigmentsArchive(data: NKSFFile(url: url).archiveData)
    }

    public static func fromNKSF(data: Data) throws -> PigmentsArchive {
        try PigmentsArchive(data: NKSFFile(data: data).archiveData)
    }
}

/// The MessagePack subset used by `NISI` chunks.
enum MessagePack {
    static func decode(_ b: [UInt8], _ pos: inout Int, limit: Int) -> Any? {
        guard pos < limit else { return nil }
        let t = b[pos]
        pos += 1
        func take(_ n: Int) -> ArraySlice<UInt8>? {
            guard pos + n <= limit else { return nil }
            defer { pos += n }
            return b[pos..<pos + n]
        }
        func be(_ n: Int) -> Int? {
            guard let s = take(n) else { return nil }
            return s.reduce(0) { $0 << 8 | Int($1) }
        }
        func string(_ n: Int) -> String? { take(n).map { String(decoding: $0, as: UTF8.self) } }
        func array(_ n: Int) -> [Any]? {
            var out = [Any]()
            for _ in 0..<n {
                guard let v = decode(b, &pos, limit: limit) else { return nil }
                out.append(v)
            }
            return out
        }
        func map(_ n: Int) -> [String: Any]? {
            var out = [String: Any]()
            for _ in 0..<n {
                guard let k = decode(b, &pos, limit: limit), let v = decode(b, &pos, limit: limit) else { return nil }
                out["\(k)"] = v
            }
            return out
        }
        switch t {
        case 0x00...0x7F: return Int(t)
        case 0xE0...0xFF: return Int(t) - 256
        case 0x80...0x8F: return map(Int(t & 0xF))
        case 0x90...0x9F: return array(Int(t & 0xF))
        case 0xA0...0xBF: return string(Int(t & 0x1F))
        case 0xC0: return NSNull()
        case 0xC2: return false
        case 0xC3: return true
        case 0xCC: return be(1)
        case 0xCD: return be(2)
        case 0xCE: return be(4)
        case 0xCF: return be(8)
        case 0xD0: return be(1).map { $0 > 127 ? $0 - 256 : $0 }
        case 0xD1: return be(2).map { $0 > 32767 ? $0 - 65536 : $0 }
        case 0xD2: return be(4).map { $0 > 2_147_483_647 ? $0 - 4_294_967_296 : $0 }
        case 0xD9: return be(1).flatMap(string)
        case 0xDA: return be(2).flatMap(string)
        case 0xDB: return be(4).flatMap(string)
        case 0xDC: return be(2).flatMap(array)
        case 0xDD: return be(4).flatMap(array)
        case 0xDE: return be(2).flatMap(map)
        case 0xDF: return be(4).flatMap(map)
        case 0xCA: return be(4).map { Double(Float(bitPattern: UInt32($0))) }
        case 0xCB: return be(8).map { Double(bitPattern: UInt64(truncatingIfNeeded: $0)) }
        default: return nil
        }
    }
}
