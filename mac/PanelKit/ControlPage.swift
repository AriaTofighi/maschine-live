import Foundation

public struct ControlPage: Decodable, Equatable {
    public struct Row: Decodable, Equatable {
        public let label: String
        public let value: String
        public let selected: Bool?
        public let meter: Int?
    }
    public let mode: String
    public let generation: Int
    public let title: String?
    public let rows: [Row]?
    public let footer: String?
    public let pads: [String]?
}
