import Foundation

/// Every button on the Maschine MK3 panel except the pads, including the 4D encoder directions
/// and the knob touch sensors.
///
/// The raw value is a stable number, `rawValue = (byte offset in the input report - 1) * 8 + bit`,
/// where byte offsets count from the start of the 0x01 report including its report ID.
/// It is safe to persist.
public enum MK3Button: Int, CaseIterable, Codable, Hashable, Sendable {
    case navPush = 0, navUp = 2, navRight = 3, navDown = 4, navLeft = 5, shift = 6, d8 = 7
    case g1 = 8, g2 = 9, g3 = 10, g4 = 11, g5 = 12, g6 = 13, g7 = 14, g8 = 15
    case notes = 16, volume = 17, swing = 18, tempo = 19, noteRepeat = 20, lock = 21
    case padMode = 24, keyboard = 25, chords = 26, step = 27, fixedVel = 28, scene = 29, pattern = 30, events = 31
    case variation = 33, duplicate = 34, select = 35, solo = 36, mute = 37, pitch = 38, mod = 39
    case performFX = 40, restart = 41, erase = 42, tap = 43, follow = 44, play = 45, rec = 46, stop = 47
    case macroSet = 48, settings = 49, arrowRight = 50, sampling = 51, mixer = 52, plugin = 53
    case channelMidi = 56, arranger = 57, browser = 58, arrowLeft = 59, fileSave = 60, auto = 61
    case d1 = 64, d2 = 65, d3 = 66, d4 = 67, d5 = 68, d6 = 69, d7 = 70, navTouch = 71
    case knobTouch8 = 72, knobTouch7 = 73, knobTouch6 = 74, knobTouch5 = 75
    case knobTouch4 = 76, knobTouch3 = 77, knobTouch2 = 78, knobTouch1 = 79

    /// The panel label of the button.
    ///
    /// The display buttons, 4D encoder, and knob touch sensors use descriptive names rather than
    /// panel labels; those names (and the page arrows' annotations) are currently in Chinese.
    /// Use ``identifier`` for a stable English key.
    public var name: String {
        switch self {
        case .navPush: return "4D 按下"
        case .navUp: return "4D 上"
        case .navRight: return "4D 右"
        case .navDown: return "4D 下"
        case .navLeft: return "4D 左"
        case .navTouch: return "4D 触摸"
        case .shift: return "SHIFT"
        case .g1: return "GROUP A"
        case .g2: return "GROUP B"
        case .g3: return "GROUP C"
        case .g4: return "GROUP D"
        case .g5: return "GROUP E"
        case .g6: return "GROUP F"
        case .g7: return "GROUP G"
        case .g8: return "GROUP H"
        case .notes: return "NOTES"
        case .volume: return "VOLUME"
        case .swing: return "SWING"
        case .tempo: return "TEMPO"
        case .noteRepeat: return "NOTE REPEAT"
        case .lock: return "LOCK"
        case .padMode: return "PAD MODE"
        case .keyboard: return "KEYBOARD"
        case .chords: return "CHORDS"
        case .step: return "STEP"
        case .fixedVel: return "FIXED VEL"
        case .scene: return "SCENE"
        case .pattern: return "PATTERN"
        case .events: return "EVENTS"
        case .variation: return "VARIATION"
        case .duplicate: return "DUPLICATE"
        case .select: return "SELECT"
        case .solo: return "SOLO"
        case .mute: return "MUTE"
        case .pitch: return "PITCH"
        case .mod: return "MOD"
        case .performFX: return "PERFORM FX"
        case .restart: return "RESTART"
        case .erase: return "ERASE"
        case .tap: return "TAP"
        case .follow: return "FOLLOW"
        case .play: return "PLAY"
        case .rec: return "REC"
        case .stop: return "STOP"
        case .macroSet: return "MACRO"
        case .settings: return "SETTINGS"
        case .arrowRight: return "▶(右翻页)"
        case .arrowLeft: return "◀(左翻页)"
        case .sampling: return "SAMPLING"
        case .mixer: return "MIXER"
        case .plugin: return "PLUG-IN"
        case .channelMidi: return "CHANNEL/MIDI"
        case .arranger: return "ARRANGER"
        case .browser: return "BROWSER"
        case .fileSave: return "FILE/SAVE"
        case .auto: return "AUTO"
        case .d1: return "屏幕键 1"
        case .d2: return "屏幕键 2"
        case .d3: return "屏幕键 3"
        case .d4: return "屏幕键 4"
        case .d5: return "屏幕键 5"
        case .d6: return "屏幕键 6"
        case .d7: return "屏幕键 7"
        case .d8: return "屏幕键 8"
        case .knobTouch1: return "旋钮触摸 1"
        case .knobTouch2: return "旋钮触摸 2"
        case .knobTouch3: return "旋钮触摸 3"
        case .knobTouch4: return "旋钮触摸 4"
        case .knobTouch5: return "旋钮触摸 5"
        case .knobTouch6: return "旋钮触摸 6"
        case .knobTouch7: return "旋钮触摸 7"
        case .knobTouch8: return "旋钮触摸 8"
        }
    }

    /// A stable English identifier: the case name, such as `"navPush"`, `"g1"`, or `"play"`.
    ///
    /// Suitable for configuration files and logs.
    public var identifier: String { String(describing: self) }

    /// Returns the ``name`` for a raw button number.
    ///
    /// Unknown numbers fall back to a generic "button N" label, which is currently in Chinese.
    public static func label(for number: Int) -> String {
        MK3Button(rawValue: number)?.name ?? "按钮 \(number)"
    }

    /// The group index: GROUP A-H map to 0-7; `nil` for every other button.
    public var groupIndex: Int? {
        let g = rawValue - MK3Button.g1.rawValue
        return (0...7).contains(g) ? g : nil
    }

    /// The display button index: display buttons 1-8 map to 0-7; `nil` for every other button.
    public var displayButtonIndex: Int? {
        switch self {
        case .d1: return 0
        case .d2: return 1
        case .d3: return 2
        case .d4: return 3
        case .d5: return 4
        case .d6: return 5
        case .d7: return 6
        case .d8: return 7
        default: return nil
        }
    }

    /// The knob touch index: knob touch sensors 1-8 map to 0-7; `nil` for every other button.
    public var knobTouchIndex: Int? {
        switch self {
        case .knobTouch1: return 0
        case .knobTouch2: return 1
        case .knobTouch3: return 2
        case .knobTouch4: return 3
        case .knobTouch5: return 4
        case .knobTouch6: return 5
        case .knobTouch7: return 6
        case .knobTouch8: return 7
        default: return nil
        }
    }

    // MARK: LED

    /// The kind of backlight a button has.
    public enum LEDKind: Sendable {
        /// White (single-color), brightness 0-63.
        case white
        /// RGB indexed color (color group × brightness level).
        case indexed
        /// No backlight (knob touch, 4D touch/push, MIXER, and others).
        case none
    }

    public var ledKind: LEDKind {
        if whiteLEDAddr != nil { return .white }
        if indexedLEDAddr != nil { return .indexed }
        return .none
    }

    /// The address of the white (single-color) LED in the 0x80 report, counting the report ID byte.
    public var whiteLEDAddr: Int? {
        switch self {
        case .channelMidi: return 1
        case .plugin: return 2
        case .arranger: return 3
        case .browser: return 4
        case .arrowLeft: return 7
        case .arrowRight: return 8
        case .fileSave: return 9
        case .settings: return 10
        case .auto: return 11
        case .macroSet: return 12
        case .d1: return 13
        case .d2: return 14
        case .d3: return 15
        case .d4: return 16
        case .d5: return 17
        case .d6: return 18
        case .d7: return 19
        case .d8: return 20
        case .volume: return 21
        case .swing: return 22
        case .noteRepeat: return 23
        case .tempo: return 24
        case .lock: return 25
        case .pitch: return 26
        case .mod: return 27
        case .performFX: return 28
        case .notes: return 29
        case .restart: return 38
        case .erase: return 39
        case .tap: return 40
        case .follow: return 41
        case .play: return 42
        case .rec: return 43
        case .stop: return 44
        case .shift: return 45
        case .fixedVel: return 46
        case .padMode: return 47
        case .keyboard: return 48
        case .chords: return 49
        case .step: return 50
        case .scene: return 51
        case .pattern: return 52
        case .events: return 53
        case .variation: return 54
        case .duplicate: return 55
        case .select: return 56
        case .solo: return 57
        case .mute: return 58
        default: return nil
        }
    }

    /// The address of the RGB indexed-color LED in the 0x80 report, counting the report ID byte.
    public var indexedLEDAddr: Int? {
        switch self {
        case .sampling: return 6
        case .g1: return 30
        case .g2: return 31
        case .g3: return 32
        case .g4: return 33
        case .g5: return 34
        case .g6: return 35
        case .g7: return 36
        case .g8: return 37
        case .navUp: return 59
        case .navLeft: return 60
        case .navRight: return 61
        case .navDown: return 62
        default: return nil
        }
    }

    // MARK: Sections

    /// Buttons grouped by physical panel section, for menus and documentation.
    ///
    /// The section names are currently in Chinese.
    public static let sections: [(name: String, buttons: [MK3Button])] = [
        ("走带", [.play, .rec, .stop, .restart, .erase, .tap, .follow]),
        ("GROUP 组", [.g1, .g2, .g3, .g4, .g5, .g6, .g7, .g8]),
        ("垫子模式", [.padMode, .keyboard, .chords, .step, .fixedVel, .scene, .pattern, .events]),
        ("屏幕键", [.d1, .d2, .d3, .d4, .d5, .d6, .d7, .d8]),
        ("编辑", [.variation, .duplicate, .select, .solo, .mute, .lock, .noteRepeat]),
        ("声音", [.volume, .swing, .tempo, .pitch, .mod, .notes, .performFX, .sampling]),
        ("导航", [.navPush, .navUp, .navDown, .navLeft, .navRight, .navTouch, .arrowLeft, .arrowRight,
                .arranger, .browser, .mixer, .plugin, .channelMidi, .fileSave, .settings, .auto, .macroSet]),
        ("其他", [.shift, .knobTouch1, .knobTouch2, .knobTouch3, .knobTouch4,
                .knobTouch5, .knobTouch6, .knobTouch7, .knobTouch8]),
    ]

    public static let groups: [MK3Button] = [.g1, .g2, .g3, .g4, .g5, .g6, .g7, .g8]
    public static let displayButtons: [MK3Button] = [.d1, .d2, .d3, .d4, .d5, .d6, .d7, .d8]
}
