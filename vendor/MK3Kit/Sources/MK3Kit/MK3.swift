import Foundation
import IOKit.hid

// MK3Kit — a native macOS SDK that talks directly to the Native Instruments Maschine MK3
// (HID input, LED feedback, dual displays).
//
// The protocol comes from community reverse engineering (MIT):
//   https://github.com/asutherland/ni-controllers-lib   report layouts, display transfer
//   https://github.com/shaduzlabs/cabl                  LED palette
// The protocol and transport paths are verified on real hardware (macOS 26); see
// "Verification Status" in the README for what is still pending a hardware regression run.

/// Hardware constants for the Maschine MK3.
public enum MK3 {
    public static let vendorID = 0x17CC
    public static let productID = 0x1600

    /// The USB interface number and bulk OUT endpoint address used by the two displays
    /// (verified on real hardware).
    public static let displayInterfaceNumber = 5
    public static let displayEndpointAddress = 4

    public static let padCount = 16
    public static let stripLEDCount = 25
    /// The eight endless knobs below the displays.
    public static let knobCount = 8
    /// The three small top knobs: MIC IN, headphones, and master volume (also endless encoders).
    public static let auxKnobCount = 3
}

/// The state of the Input Monitoring TCC permission.
///
/// **When access is denied, macOS silently drops all HID output (every LED stays dark while the
/// API still reports success), and input may stop arriving as well.**
/// TCC attributes the permission to the responsible process: launch the app by double-clicking
/// it or with `open`. Running the binary directly from a terminal charges the permission to the
/// terminal app instead. After ad-hoc re-signing, toggle the switch off and back on in
/// System Settings.
public enum MK3InputMonitoringAccess: Equatable {
    case granted
    case denied
    case undetermined

    public static var current: MK3InputMonitoringAccess {
        switch IOHIDCheckAccess(kIOHIDRequestTypeListenEvent) {
        case kIOHIDAccessTypeGranted: return .granted
        case kIOHIDAccessTypeDenied: return .denied
        default: return .undetermined
        }
    }

    /// Triggers the system permission prompt and registers the current app in the Input Monitoring list.
    ///
    /// - Returns: Whether access is granted after the call.
    @discardableResult
    public static func request() -> Bool {
        IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
    }

    /// A deep link to System Settings > Privacy & Security > Input Monitoring.
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent")!
}

/// The shared logging switch.
///
/// Enable verbose logging with the environment variable `MK3KIT_LOG=1` (the legacy name
/// `M2R_HID_LOG` is still honored) or by setting ``verbose`` at runtime.
/// Log lines are prefixed with `MK3Kit:`; their messages are currently in Chinese.
public enum MK3Log {
    public static var verbose: Bool = {
        let env = ProcessInfo.processInfo.environment
        return env["MK3KIT_LOG"] == "1" || env["M2R_HID_LOG"] == "1"
    }()

    static func info(_ message: @autoclosure () -> String) {
        NSLog("MK3Kit: %@", message())
    }

    static func debug(_ message: @autoclosure () -> String) {
        guard verbose else { return }
        NSLog("MK3Kit: %@", message())
    }
}
