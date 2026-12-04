# ``MK3Kit``

A native macOS SDK that talks directly to the Native Instruments **Maschine MK3**: HID input, LED feedback, and the dual displays, with no NI software and no MIDI mode required.

**English** | [简体中文](https://github.com/chaoyi-ai/MK3Kit/blob/main/Documentation/zh-CN/MK3Kit.md)

## Overview

MK3Kit turns a Maschine MK3 into a programmable control surface:

- **Input**: 16 pressure-sensitive pads, 60+ buttons, 8 + 3 endless knobs, the 4D encoder, and the touch strip, with USB hot-plug
- **LED feedback**: every button backlight, the 16 pads, and the 25-segment touch strip, in 18 color groups × 4 brightness levels
- **Dual displays**: 2 × 480×272 RGB565, drawn straight from a `CGImage` or a `CGContext` closure
- **A pure protocol layer** that can be used on its own: the parser, LED frames, and display protocol packing are all value types with no IOKit dependency

Three objects make up the entire API surface:

| Object | Responsibility |
|---|---|
| ``MK3HIDEngine`` | Matches the device, delivers ``MK3Event``, writes ``MK3LEDFrame`` |
| ``MK3DisplayEngine`` | Claims exclusive access to the USB display interface, sends pixels |
| ``MK3InputMonitoringAccess`` | Checks and requests the Input Monitoring permission |

```swift
import MK3Kit

let hid = MK3HIDEngine()
hid.onEvent = { print($0) }
hid.onConnected = { connected in
    guard connected else { return }
    var f = MK3LEDFrame()
    f.setPad(0, color: .magenta, brightness: .bright)
    hid.push(frame: f)
}
hid.start()
```

> Important: If the LEDs stay dark or no input arrives, nine times out of ten it is the **Input Monitoring permission**. Read <doc:Permissions> first.

This DocC catalog, including the symbol reference built in Xcode (Product > Build Documentation), is in English. A Simplified Chinese version of every article is in [Documentation/zh-CN](https://github.com/chaoyi-ai/MK3Kit/tree/main/Documentation/zh-CN) on GitHub.

## Topics

### Essentials

- <doc:GettingStarted>
- <doc:Permissions>
- <doc:Troubleshooting>

### Guides

- <doc:Input>
- <doc:LEDs>
- <doc:Displays>

### Hardware Reference

- <doc:Protocol>

### Engines

- ``MK3HIDEngine``
- ``MK3DisplayEngine``
- ``MK3DisplayError``

### Input Events

- ``MK3Event``
- ``MK3Button``
- ``MK3InputParser``

### Lighting

- ``MK3LEDFrame``
- ``MK3ColorGroup``
- ``MK3Brightness``

### Display Protocol

- ``MK3DisplayProtocol``

### System

- ``MK3``
- ``MK3InputMonitoringAccess``
- ``MK3Log``
