import Foundation
import PadKit

public struct ControlPage: Decodable, Equatable {
    public struct Row: Decodable, Equatable {
        public let label: String
        public let value: String
        public let selected: Bool?
        public fileprivate(set) var meter: Int?
    }
    public let mode: String
    public let generation: Int
    public let title: String?
    public private(set) var rows: [Row]?
    public let footer: String?
    public let preview: String?
    public let localFile: String?
    public let notes: [Int]?
    public let routingNotice: String?
    public let lights: [String]?
    public let columns: [String]?
    public let scenes: [String]?
    public let softKeys: [Int]?
    public let pads: [String]?
    public let clock: BeatAnchor?

    @discardableResult
    public mutating func applyMeters(_ levels: [Int], generation: Int) -> Bool {
        guard mode == "Mixer", self.generation == generation, rows?.count == levels.count else { return false }
        for index in levels.indices { rows?[index].meter = levels[index] }
        return true
    }
}
