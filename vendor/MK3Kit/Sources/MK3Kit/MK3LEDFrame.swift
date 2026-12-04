import Foundation

/// The 18 color groups of the NI indexed-color palette (indexed color byte = color group × 4 + brightness 0-3).
///
/// Case names follow cabl and don't always match the color you see. By raw value, each group looks like:
/// 1 red, 2 orange-red, 3 orange, 4 yellow, 5 yellow-green, 6 lime, 7 green, 8 mint, 9 cyan,
/// 10 sky blue, 11 blue, 12 violet, 13 purple, 14 magenta, 15 pink, 16 warm red, 17 white.
public enum MK3ColorGroup: Int, CaseIterable, Codable, Sendable {
    case off = 0
    case red, orange, lightOrange, warmYellow, yellow, lime, green, mint
    case cyan, turquoise, blue, plum, violet, purple, magenta, fuchsia
    case white
}

/// Brightness levels for indexed colors (NI's official semantics).
///
/// Level 0 is nearly invisible in daylight; use ≥1 for steady lighting and 3 for trigger feedback.
public enum MK3Brightness: Int, CaseIterable, Sendable {
    case dim = 0
    case dimFlash = 1
    case bright = 2
    case flash = 3
}

/// An LED frame for the whole device: report 0x80 (62 bytes of button LEDs) plus report 0x81
/// (25 touch strip LEDs and 16 pads, as indexed colors).
///
/// A plain value type. `MK3HIDEngine.push(frame:)` compares it with the previous frame and skips
/// the USB write when they are identical.
public struct MK3LEDFrame: Equatable, Sendable {
    /// The 0x80 payload (without the report ID): 0-63 for white buttons, color group × 4 + brightness for indexed-color buttons.
    public var buttons: [UInt8] {
        get { Array(report80.dropFirst()) }
        set { report80 = [0x80] + newValue }
    }
    /// The 0x81 payload (without the report ID): `[0..<25]` touch strip LEDs, `[25..<41]` pads 1-16.
    public var padsStrip: [UInt8] {
        get { Array(report81.dropFirst()) }
        set { report81 = [0x81] + newValue }
    }

    public init() {}

    /// A frame with every LED off.
    public static let off = MK3LEDFrame()

    // MARK: Indexed color encoding

    public static func indexed(_ colorGroup: Int, _ brightness: Int) -> UInt8 {
        UInt8(max(0, min(17, colorGroup)) * 4 + max(0, min(3, brightness)))
    }

    public static func indexed(_ color: MK3ColorGroup, _ brightness: MK3Brightness) -> UInt8 {
        indexed(color.rawValue, brightness.rawValue)
    }

    // MARK: Buttons

    /// Sets a white (single-color) button to brightness 0-63 (no effect on indexed-color buttons).
    public mutating func setWhiteButton(_ b: MK3Button, brightness: UInt8) {
        guard let addr = b.whiteLEDAddr, addr >= 1, addr <= 62 else { return }
        report80[addr] = min(63, brightness)
    }

    /// Sets an indexed-color button (GROUP A-H / SAMPLING / the four 4D directions) to color group 0-17
    /// and brightness 0-3 (no effect on white buttons).
    public mutating func setIndexedButton(_ b: MK3Button, colorGroup: Int, brightness: Int) {
        guard let addr = b.indexedLEDAddr, addr >= 1, addr <= 62 else { return }
        report80[addr] = Self.indexed(colorGroup, brightness)
    }

    public mutating func setIndexedButton(_ b: MK3Button, color: MK3ColorGroup, brightness: MK3Brightness) {
        setIndexedButton(b, colorGroup: color.rawValue, brightness: brightness.rawValue)
    }

    /// Sets any button, choosing white (brightness mapped 0-3 → 0/21/42/63) or indexed color
    /// automatically from its LED kind.
    public mutating func setButton(_ b: MK3Button, color: MK3ColorGroup, brightness: MK3Brightness) {
        switch b.ledKind {
        case .white: setWhiteButton(b, brightness: UInt8(brightness.rawValue * 21))
        case .indexed: setIndexedButton(b, color: color, brightness: brightness)
        case .none: break
        }
    }

    // MARK: Pads

    /// Sets pad 0-15 (HID index 0 is top-left, row by row).
    public mutating func setPad(_ i: Int, colorGroup: Int, brightness: Int) {
        guard i >= 0, i < 16 else { return }
        report81[26 + i] = Self.indexed(colorGroup, brightness)
    }

    public mutating func setPad(_ i: Int, color: MK3ColorGroup, brightness: MK3Brightness) {
        setPad(i, colorGroup: color.rawValue, brightness: brightness.rawValue)
    }

    public mutating func setAllPads(color: MK3ColorGroup, brightness: MK3Brightness) {
        for i in 0..<16 { setPad(i, color: color, brightness: brightness) }
    }

    // MARK: Touch strip

    /// Sets touch strip LED 0-24 (left to right).
    public mutating func setStripLED(_ i: Int, colorGroup: Int, brightness: Int) {
        guard i >= 0, i < 25 else { return }
        report81[1 + i] = Self.indexed(colorGroup, brightness)
    }

    public mutating func setStripLED(_ i: Int, color: MK3ColorGroup, brightness: MK3Brightness) {
        setStripLED(i, colorGroup: color.rawValue, brightness: brightness.rawValue)
    }

    public mutating func setAllStrip(color: MK3ColorGroup, brightness: MK3Brightness) {
        for i in 0..<25 { setStripLED(i, color: color, brightness: brightness) }
    }

    // MARK: Reports

    /// The complete output report including the report ID prefix (63 bytes).
    ///
    /// If you bring your own HID transport stack:
    /// `IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0x80, report80, 63)` — the buffer
    /// **must** include the prefix.
    public private(set) var report80 = [0x80] + [UInt8](repeating: 0, count: 62)
    /// The complete output report including the report ID prefix (42 bytes).
    public private(set) var report81 = [0x81] + [UInt8](repeating: 0, count: 41)
}
