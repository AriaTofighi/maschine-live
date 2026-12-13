import Foundation

public enum PageMode: String, CaseIterable {
    case drum = "Drum"
    case arrange = "Arrange"
    case mixer = "Mixer"
    case device = "Device"
    case channel = "Channel"
    case session = "Session"
    case keys = "Keys"
    case chords = "Chords"
    case step = "Step"
    case browser = "Browser"

    public var isSoundPage: Bool { self == .drum || self == .keys || self == .chords }
    public var isGrid: Bool { self == .session || self == .step }
    public var controlsPads: Bool { isSoundPage || isGrid }
}

public struct ShortcutProfile: Codable {
    public struct Binding: Codable, Equatable {
        public let control: String
        public let mode: String
        public let modifier: String
        public let action: String
        public let track: String?
    }
    public let version: Int
    public let bindings: [Binding]

    // These inputs are interpreted by the performance and page engines, including release handling.
    private static let protected = (1...16).map { "shift.pad" + String($0) } + ["none.tap", "swing.encoder", "none.noteRepeat"]
    private static let controls = Set((1...8).map { "g" + String($0) } + ["notes", "restart", "fileSave"])
    public static let modes = PageMode.allCases.map(\.rawValue)
    /// Group A–H select tracks 1–8 by default; add bindings to override them.
    public static let factory = ShortcutProfile(version: 1, bindings: [])

    public func validate() throws {
        func invalid(_ reason: String) -> NSError {
            NSError(domain: "MK3Live.Mappings", code: 1, userInfo: [NSLocalizedDescriptionKey: reason])
        }
        guard version == 1, bindings.count <= 256 else { throw invalid("Unsupported version or more than 256 shortcuts") }
        var used = Set<String>()
        for b in bindings {
            let chord = b.modifier + "." + b.control
            guard !Self.protected.contains(chord), Self.controls.contains(b.control) else {
                throw invalid("Reserved or unknown control: " + chord)
            }
            guard ["none", "shift"].contains(b.modifier), b.mode == "*" || Self.modes.contains(b.mode) else {
                throw invalid("Unknown mode or modifier: " + chord)
            }
            let actions = ["transport.play", "transport.stop", "transport.tap", "transport.capture", "transport.metronome",
                           "edit.undo", "edit.redo", "edit.drums"]
            guard actions.contains(b.action) || Self.modes.contains(where: { "page." + $0 == b.action }) else {
                throw invalid("Unknown action: " + b.action)
            }
            if b.action == "edit.drums" {
                guard let track = b.track, !track.isEmpty, track.count <= 128 else { throw invalid("Name the drum track") }
            } else if b.track != nil { throw invalid("Only edit.drums takes a track") }
            for mode in b.mode == "*" ? Self.modes : [b.mode] {
                guard used.insert(mode + "." + chord).inserted else { throw invalid("Duplicate shortcut: " + mode + "." + chord) }
            }
        }
    }

    public func match(_ control: String, mode: String, shift: Bool) -> Binding? {
        bindings.first { $0.control == control && ($0.mode == "*" || $0.mode == mode) && $0.modifier == (shift ? "shift" : "none") }
    }

    public static func read(_ file: URL) throws -> ShortcutProfile {
        let profile = try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
        try profile.validate()
        return profile
    }

    public static func restore(_ file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(factory).write(to: file, options: .atomic)
    }
}
