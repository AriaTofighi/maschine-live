# MK3Kit 🎛

![Swift 5.9+](https://img.shields.io/badge/Swift-5.9%2B-orange) ![macOS 14+](https://img.shields.io/badge/macOS-14%2B-blue) ![License MIT](https://img.shields.io/badge/license-MIT-green) ![Tests 32](https://img.shields.io/badge/tests-32%20passing-brightgreen)

**English** | [简体中文](README.zh-CN.md)

**A native macOS SDK for talking directly to the Native Instruments Maschine MK3** (Swift Package, no third-party dependencies).
No NI software and no MIDI mode required — just plug it in over USB:

| Capability | Types | Details |
|---|---|---|
| **Input** | `MK3HIDEngine` + `MK3InputParser` | 16 pressure-sensitive pads, 60+ buttons, 8 + 3 endless knobs, 4D encoder, touch strip; hot-plug |
| **LED feedback** | `MK3LEDFrame` | Every button backlight (white 0-63 / indexed color, 18 color groups × 4 brightness levels), 16 pads, 25-segment touch strip |
| **Displays** | `MK3DisplayEngine` + `MK3DisplayProtocol` | 2 × 480×272 RGB565; draw with a `CGImage` or a `CGContext` closure |
| **Diagnostics** | `MK3InputMonitoringAccess`, `MK3DisplayEngine.runningNIAgents()` | Permission self-check, detection of NI background agents holding the device |

The protocol and transport paths (input parsing, LED write format, display transfer) are all verified on real hardware with macOS 26; see "Verification Status" at the end. The protocol comes from community reverse engineering (MIT):
[ni-controllers-lib](https://github.com/asutherland/ni-controllers-lib) (report layout, displays) and
[cabl](https://github.com/shaduzlabs/cabl) (palette).

## Documentation

The DocC catalog [`Sources/MK3Kit/MK3Kit.docc/`](Sources/MK3Kit/MK3Kit.docc/) is in English. Read it directly on GitHub, or use **Product → Build Documentation** in Xcode for a searchable reference that includes every symbol. A Simplified Chinese mirror lives in [`Documentation/zh-CN/`](Documentation/zh-CN/).

| Article | Covers |
|---|---|
| [Getting Started](Sources/MK3Kit/MK3Kit.docc/GettingStarted.md) | Installation (SPM / Xcode / copying the sources), a minimal app, the demo |
| [Permissions and Launching](Sources/MK3Kit/MK3Kit.docc/Permissions.md) | Input Monitoring (TCC), launching with `open`, re-signing, sandboxing |
| [Input: Pads, Buttons, Knobs, and the Touch Strip](Sources/MK3Kit/MK3Kit.docc/Input.md) | Pad order, pressure, buttons, virtual knob values and alignment, 4D encoder, touch strip calibration |
| [LED Feedback](Sources/MK3Kit/MK3Kit.docc/LEDs.md) | Whole-frame model, the two LED kinds, the 18-color palette, brightness semantics, report format |
| [Displays](Sources/MK3Kit/MK3Kit.docc/Displays.md) | Claim state machine, NI background agents taking the interface, drawing, byte order, performance |
| [Hardware Protocol Reference](Sources/MK3Kit/MK3Kit.docc/Protocol.md) | HID report layout, full table of the 72 button numbers / LED addresses, display transfer packets, practical IOKit notes |
| [Troubleshooting](Sources/MK3Kit/MK3Kit.docc/Troubleshooting.md) | By symptom: LEDs stay dark / no events / odd knob behavior / black displays / crashes |
| [CHANGELOG](CHANGELOG.md) | Release history |
| [CLAUDE.md](CLAUDE.md) | One-page primer for AI assistants and contributors (English): API surface, invariants, threading model, conventions |

Build a static site from the command line (deployable to GitHub Pages):

```bash
xcodebuild docbuild -scheme MK3Kit -destination 'platform=macOS' -derivedDataPath .dd
# Output: .dd/Build/Products/Debug/MK3Kit.doccarchive (double-click to open in Xcode;
# to convert to a static site: $(xcrun --find docc) process-archive transform-for-static-hosting .dd/Build/Products/Debug/MK3Kit.doccarchive --output-path docs --hosting-base-path MK3Kit)
```

## Installation

```swift
// Package.swift
dependencies: [
    .package(url: "https://github.com/chaoyi-ai/MK3Kit.git", from: "0.1.0"),
    // or a local path: .package(path: "../MK3Kit"), or copy it into your repo / add a git submodule
],
targets: [
    .target(name: "YourApp", dependencies: [.product(name: "MK3Kit", package: "MK3Kit")]),
]
```

Xcode projects: File → Add Package Dependencies… → enter `https://github.com/chaoyi-ai/MK3Kit` (or choose Add Local… and pick the directory).
Requires macOS 14 or later. IOUSBHost is used through its `__`-prefixed refined-for-Swift interfaces, tested with Xcode 26 (Xcode 16 should be compatible in theory, but is unverified).

## 60-Second Quick Start

```swift
import MK3Kit

let hid = MK3HIDEngine()
let display = MK3DisplayEngine()
display.autoRetryInterval = 5   // Re-claim every 5 s if NI background agents take the displays (optional)

hid.onConnected = { connected in
    print(connected ? "MK3 connected" : "MK3 disconnected")
    if connected {
        // LEDs: pad 1 solid magenta, PLAY white, GROUP A green
        var f = MK3LEDFrame()
        f.setPad(0, color: .magenta, brightness: .bright)
        f.setWhiteButton(.play, brightness: 40)
        f.setIndexedButton(.g1, color: .green, brightness: .flash)
        hid.push(frame: f)
        // Displays: waiting briefly after HID is ready before claiming the USB interface is more reliable
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { display.claim() }
    } else {
        display.release()
    }
}

hid.onEvent = { event in
    switch event {
    case .padDown(let i, let pressure): print("PAD \(i + 1) pressure \(pressure)")
    case .button(.play, true):          print("PLAY pressed")
    case .knobAbsolute(let k, let v):   print("Knob \(k + 1) → \(v)")   // 0-7: below the displays; 8/9/10: small top knobs
    case .encoder(let d):               print("4D \(d > 0 ? "clockwise" : "counter-clockwise")")
    case .strip(let pos):               print("Touch strip \(pos.map(String.init) ?? "released")")
    default: break
    }
}

display.onStatus = { status in
    guard status == .connected else { return }
    display.send(display: 0) { ctx in            // Left display: CoreGraphics closure (origin at the bottom left)
        ctx.setFillColor(red: 0.1, green: 0.1, blue: 0.2, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 272))
    }
    display.send(display: 1, image: someCGImage) // Right display: any CGImage, scaled automatically
}

hid.start()
```

Run a playable example (device must be plugged in):

```bash
cd MK3Kit && swift run MK3KitDemo
```

The demo prints every event and lights pads as you hit them. If events print but no LEDs light up, read the Input Monitoring rule below and [Troubleshooting](Sources/MK3Kit/MK3Kit.docc/Troubleshooting.md).

## Read This First: Two Rules Learned on Real Hardware

### 1. The Input Monitoring permission

Without it, **macOS silently drops every LED write (while the API still reports success!)**, and input may stop arriving too.
`MK3HIDEngine.start()` checks the permission and requests it; you can also inspect `MK3InputMonitoringAccess.current` at any time
and open System Settings directly with `MK3InputMonitoringAccess.settingsURL`.

- TCC attributes the permission to the responsible process: **your app must be launched by double-clicking it or with `open`**. Running the binary directly from a terminal assigns the permission to the terminal instead.
- When you run the demo with `swift run`, the permission belongs to your terminal app (Terminal / iTerm / VS Code).
- After ad-hoc re-signing, TCC may keep matching a stale record: toggle the switch off and on once.

### 2. Exclusive access to the display USB interface

With NI software installed, launchd starts **NIHostIntegrationAgent** when the device is plugged in, and it takes exclusive access to interface 5.
`claim()` then yields `.busy("屏幕被 NI 后台占用(…)")` (the message is currently in Chinese). To free the interface:

```bash
pkill -f NIHostIntegrationAgent; pkill -f NIHardwareAgent
```

They do not respawn right away (they come back after a reboot or when NI software is opened). `MK3DisplayEngine.currentExclusiveOwner()` reports which process holds the interface.
HID input and LEDs are **not** affected.

## API at a Glance

### Events: `MK3Event`

| case | Meaning |
|---|---|
| `.button(MK3Button, Bool)` | Button down / up (including the 4D encoder's four directions + push + touch, and the 8 knob touches) |
| `.padDown(i, pressure)` / `.padPressure` / `.padUp(i)` | Pads 0-15 (**HID index 0 = top left**, then left to right, top to bottom — the opposite of the NI software's drum-machine order, which starts at the bottom left); 12-bit pressure |
| `.knobAbsolute(i, 0…127)` | The knobs are endless (wrapping) encoders; the parser maintains a virtual absolute value where one full turn ≈ the full range, with a built-in jitter dead zone |
| `.encoder(±1)` | 4D encoder |
| `.strip(Int?)` | Touch strip, 14-bit, dynamic range calibration; nil = released |

### LEDs: `MK3LEDFrame`

- `setPad(i, color:brightness:)` / `setStripLED(i, …)` / `setAllPads` / `setAllStrip`
- `setWhiteButton(_, brightness: 0…63)` (white buttons) / `setIndexedButton(_, color:brightness:)` (GROUP A-H, SAMPLING, 4D directions) / `setButton` picks the kind automatically
- Color groups, `MK3ColorGroup`: red orange lightOrange warmYellow yellow lime green mint cyan turquoise blue plum violet purple magenta fuchsia white (+ off)
- Brightness, `MK3Brightness`: dim (nearly invisible in daylight) / dimFlash / bright / flash; use ≥ dimFlash for steady lights and flash for feedback
- `MK3HIDEngine.setKnobValue(i, v)` / `knobValues`: set a knob's initial virtual value (align it first when taking over, say, system volume, so it doesn't jump on first touch)
- `report80` / `report81`: complete reports including the report ID prefix, for people bringing their own HID stack — **the buffer must include the prefix** (63 / 42 bytes); a bare payload has no effect on macOS 26
- `MK3HIDEngine.push(frame:)` is thread-safe and skips the USB write when the frame matches the previous one, so calling it every frame is fine (≤ 25 fps recommended)

### Displays: `MK3DisplayEngine`

- `claim()` / `release()`; status `.off / .connected / .busy(String)` is delivered on the main thread via `onStatus`, and `lastError` is a structured `MK3DisplayError`
- `autoRetryInterval = 5`: after a failed claim or an interrupted transfer, keep re-claiming until it succeeds or `release()` is called
- `send(display: 0|1, pixels565:)`, `send(display:image:)`, `send(display:) { ctx in … }`, `clear()` — callable from any thread; **only the latest frame per display is kept** (backlog is dropped automatically) and unchanged content is skipped; `invalidateCache()` forces a resend
- Wrong colors (red and blue swapped) → `bigEndian: false`
- `MK3DisplayProtocol.makeCanvas()` gives you a 480×272 sRGB canvas (antialiasing off by default; pixel-art friendly)

### Protocol Only, Bring Your Own Transport?

`MK3InputParser` (`parse(reportID:bytes:)` accepts reports with or without the ID prefix), `MK3LEDFrame`, and `MK3DisplayProtocol.fullFrameTransfer`
are all pure value types with no IOKit dependency, so they work with hidapi, libusb, or any other stack.

## Testing

```bash
cd MK3Kit && swift test               # 32 tests: parser / LED layout / display protocol / doc snippets / doc consistency (no hardware needed)
python3 Scripts/docs.py check         # bilingual docs: structure parity, links, untranslated text, generated tables
```

## Verification Status

To be upfront about what has and hasn't been tested:

| Item | Status |
|---|---|
| Input parsing (pads / buttons / knobs / 4D / touch strip range and debouncing), LED write format (ID prefix), display transfer (interface 5 / endpoint 4 / packet format), NI background agent diagnostics, Input Monitoring permission behavior | ✅ Verified on real hardware (in the MK3RUN app; the code was moved over verbatim) |
| Locking inside `push(frame:)`, callback unregistration in `stop()`/`deinit`, per-display latest-frame coalescing, `autoRetryInterval` | ⚠️ Added after extraction from MK3RUN; covered only by unit tests and logic review, **pending a hardware regression run** (one pass of `swift run MK3KitDemo` covers it) |
| Sandboxed apps, partial display (region) refresh, Xcode 16 | ❌ Unverified |

## Localization

The documentation is bilingual. English is the default and the source of truth: `README.md`, `CHANGELOG.md`, the DocC articles, `CLAUDE.md`, and source comments.
Simplified Chinese mirrors live in `README.zh-CN.md`, `CHANGELOG.zh-CN.md`, and `Documentation/zh-CN/`; `python3 Scripts/docs.py check` keeps both languages structurally in sync.

Runtime strings are currently in Chinese: the descriptive labels in `MK3Button.name` and the `sections` names, MK3Kit log lines, `MK3DisplayError` descriptions, and `MK3DisplayEngine.Status.busy` messages. Use `MK3Button.identifier` when you need stable English keys.

## Layout

```
MK3Kit/
  Package.swift
  README.md                 this page (English)
  README.zh-CN.md           Simplified Chinese mirror
  CHANGELOG.md              release history (English)
  CHANGELOG.zh-CN.md        Simplified Chinese mirror
  CLAUDE.md                 primer for AI assistants and contributors
  LICENSE                   MIT
  Documentation/zh-CN/      Simplified Chinese articles
  Scripts/docs.py           table generator + docs checks
  Sources/MK3Kit/
    MK3.swift               constants, Input Monitoring permission, logging switch (MK3KIT_LOG=1)
    MK3Button.swift         button enum, LED addresses, sections
    MK3Event.swift          input events
    MK3InputParser.swift    report parsing (pure logic)
    MK3LEDFrame.swift       LED frame, palette
    MK3HIDEngine.swift      IOHIDManager engine (hot-plug, LED writes)
    MK3DisplayProtocol.swift display protocol packing + CoreGraphics helpers
    MK3DisplayEngine.swift  IOUSBHost display transfer
    MK3Kit.docc/            English DocC
  Sources/MK3KitDemo/       runnable example
  Tests/MK3KitTests/        XCTest (incl. DocConsistencyTests)
```

MIT (same as upstream).
