import Compression
import Foundation

/// gzip (RFC 1952) on top of Apple's Compression framework, whose `COMPRESSION_ZLIB` is a raw DEFLATE stream.
/// No subprocess, no zlib linkage.
public enum Gzip {
    public enum GzipError: Error, CustomStringConvertible {
        case notGzip, truncated, inflateFailed, checksumMismatch

        public var description: String {
            switch self {
            case .notGzip: return "not a gzip stream"
            case .truncated: return "truncated gzip stream"
            case .inflateFailed: return "gzip data could not be inflated"
            case .checksumMismatch: return "gzip checksum mismatch"
            }
        }
    }

    private static let crcTable: [UInt32] = (0..<256).map { n -> UInt32 in
        var c = UInt32(n)
        for _ in 0..<8 { c = (c & 1) != 0 ? 0xEDB8_8320 ^ (c >> 1) : c >> 1 }
        return c
    }

    static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes { c = crcTable[Int((c ^ UInt32(b)) & 0xFF)] ^ (c >> 8) }
        return c ^ 0xFFFF_FFFF
    }

    public static func compress(_ data: Data) throws -> Data {
        let src = [UInt8](data)
        if src.isEmpty { return Data([0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 0xFF, 0x03, 0, 0, 0, 0, 0, 0, 0, 0, 0]) }
        var capacity = src.count + src.count / 8 + 4096
        var deflated = [UInt8]()
        while true {
            var dst = [UInt8](repeating: 0, count: capacity)
            let n = src.withUnsafeBufferPointer { s -> Int in
                dst.withUnsafeMutableBufferPointer { d in
                    compression_encode_buffer(d.baseAddress!, capacity, s.baseAddress ?? UnsafePointer(bitPattern: 1)!, src.count, nil, COMPRESSION_ZLIB)
                }
            }
            if n > 0 || src.isEmpty {
                deflated = Array(dst[0..<n])
                break
            }
            capacity *= 2
            if capacity > 1 << 31 { throw GzipError.inflateFailed }
        }
        var out: [UInt8] = [0x1F, 0x8B, 8, 0, 0, 0, 0, 0, 0, 0xFF]
        out.reserveCapacity(out.count + deflated.count + 8)
        out += deflated
        let crc = crc32(src)
        let size = UInt32(truncatingIfNeeded: src.count)
        for shift in stride(from: 0, to: 32, by: 8) { out.append(UInt8((crc >> UInt32(shift)) & 0xFF)) }
        for shift in stride(from: 0, to: 32, by: 8) { out.append(UInt8((size >> UInt32(shift)) & 0xFF)) }
        return Data(out)
    }

    public static func decompress(_ data: Data) throws -> Data {
        let b = [UInt8](data)
        guard b.count >= 18, b[0] == 0x1F, b[1] == 0x8B, b[2] == 8 else { throw GzipError.notGzip }
        let flags = b[3]
        var p = 10
        if flags & 4 != 0 {
            guard p + 2 <= b.count else { throw GzipError.truncated }
            p += 2 + Int(b[p]) + Int(b[p + 1]) << 8
        }
        for bit: UInt8 in [8, 16] where flags & bit != 0 {
            while p < b.count, b[p] != 0 { p += 1 }
            p += 1
        }
        if flags & 2 != 0 { p += 2 }
        guard p < b.count - 8 else { throw GzipError.truncated }
        let tail = b.count - 8
        let crc = (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[tail + $1]) << UInt32(8 * $1) }
        let size = (0..<4).reduce(UInt32(0)) { $0 | UInt32(b[tail + 4 + $1]) << UInt32(8 * $1) }
        let deflated = Array(b[p..<tail])
        if size == 0, crc == 0, deflated == [0x03, 0x00] { return Data() }
        // ISIZE is the length mod 2^32; try it first and grow if the stream turns out to be longer.
        var capacity = max(Int(size), 1)
        for _ in 0..<4 {
            var dst = [UInt8](repeating: 0, count: capacity)
            let n = deflated.withUnsafeBufferPointer { s -> Int in
                dst.withUnsafeMutableBufferPointer { d in
                    compression_decode_buffer(d.baseAddress!, capacity, s.baseAddress!, deflated.count, nil, COMPRESSION_ZLIB)
                }
            }
            if n > 0 && (n < capacity || n == Int(size)) {
                dst.removeLast(dst.count - n)
                guard UInt32(truncatingIfNeeded: n) == size, crc32(dst) == crc else { throw GzipError.checksumMismatch }
                return Data(dst)
            }
            capacity = capacity * 2 + 1024
        }
        throw GzipError.inflateFailed
    }
}
