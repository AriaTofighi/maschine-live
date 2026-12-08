import CryptoKit
import Foundation

/// A Pigments state's identity: the first 12 lowercase hex digits of the SHA-256 of its archive bytes. It lives in the
/// name of the Rack chain that holds the plug-in (`Pigments · 3fa2c19e0b4d`).
public enum PigmentsID {
    public static let length = 12
    public static let chainPrefix = "Pigments · "

    public static func make(archive: Data) -> String {
        SHA256.hash(data: archive).prefix(6).map { String(format: "%02x", $0) }.joined()
    }

    public static func chainName(id: String) -> String { chainPrefix + id }

    /// The id at the end of a chain name, or nil when the name does not end in 12 hex digits.
    public static func parse(chainName: String) -> String? {
        let scalars = Array(chainName.lowercased().unicodeScalars)
        guard scalars.count >= length else { return nil }
        let tail = scalars.suffix(length)
        guard tail.allSatisfy({ ("0"..."9").contains($0) || ("a"..."f").contains($0) }) else { return nil }
        // A longer hex run is not an id.
        if scalars.count > length {
            let before = scalars[scalars.count - length - 1]
            if ("0"..."9").contains(before) || ("a"..."f").contains(before) { return nil }
        }
        return String(String.UnicodeScalarView(tail))
    }
}
