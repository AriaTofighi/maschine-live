# Input: Pads, Buttons, Knobs, and the Touch Strip

What each ``MK3Event`` case means, the value ranges observed on real hardware, and the pitfalls.

**English** | [简体中文](https://github.com/chaoyi-ai/MK3Kit/blob/main/Documentation/zh-CN/Input.md)

## Event Overview

| Event | Fires when | Values |
|---|---|---|
| ``MK3Event/button(_:_:)`` | Any button is pressed or released | ``MK3Button`` + Bool |
| ``MK3Event/padDown(_:_:)`` | Pad pressure crosses the threshold | Pad 0-15, pressure 257-4095 |
| ``MK3Event/padPressure(_:_:)`` | Pressure changes on a held pad (aftertouch) | Pad 0-15, pressure 257-4095 |
| ``MK3Event/padUp(_:)`` | Pressure falls back to or below the threshold | Pad 0-15 |
| ``MK3Event/knobAbsolute(_:_:)`` | A knob turns (debounced) | Knob 0-10, value 0-127 |
| ``MK3Event/encoder(_:)`` | Each detent of the 4D encoder | +1 clockwise / -1 counter-clockwise |
| ``MK3Event/strip(_:)`` | Touch strip touched, moved, or released | 0-16383, `nil` = released |

All events are delivered on the **main thread**.

## Pads

### Numbering

HID index **0 = top left**, increasing left to right, then top to bottom:

```
 0  1  2  3
 4  5  6  7
 8  9 10 11
12 13 14 15
```

> Warning: This is the **opposite** of the drum-machine convention in NI software (bottom left = PAD 1). The panel labels on the hardware follow the NI order. How you label pads in your UI is up to you; the SDK only reports HID indices.

### Pressure

12-bit (0-4095). The threshold ``MK3InputParser/pressThreshold`` (256) has hysteresis: pressure > 256 counts as pressed, ≤ 256 as released.
`padDown` carries the pressure at the moment the threshold was first crossed, which you can use as velocity; for a more realistic velocity, take the peak `padPressure` within ~10 ms after the press.

A single report carries up to 21 pad entries. Multiple pads in the same report are split into separate events, in report order.

## Buttons

``MK3Button`` covers all 72 pressable or touchable positions on the panel other than the pads: transport, GROUP A-H, pad modes, display buttons 1-8,
the 4D encoder's four directions + push + touch, and **touch detection** on the eight knobs below the displays (fires as soon as a finger touches the knob cap, before it turns).

- On connection, the engine reads the current button state so the first press works even if the MK3 sends no idle reports. Buttons already held stay silent until released. If the read fails, the first incoming button report establishes the baseline.
- Two indicator bits in the report that are not buttons are filtered out: pedal connected (1.1) and microphone connected (5.0)
- `MK3Button.rawValue` is stable and safe to persist; ``MK3Button/identifier`` is the English case name (`"play"`), and ``MK3Button/name`` is the panel label (currently in Chinese for descriptive labels, such as those of the 4D encoder, display buttons, knob touch, and page arrows, and for `sections` names; use `identifier` for stable English keys)
- ``MK3Button/groupIndex`` / ``MK3Button/displayButtonIndex`` / ``MK3Button/knobTouchIndex`` map grouped buttons to 0-7
- ``MK3Button/sections`` groups buttons by physical panel area, ready to use for pickers

## Knobs

The MK3's eight knobs below the displays and the three small top knobs (MIC IN, headphones, master volume) are all **endless (wrapping) encoders**; the hardware reports only a raw position of 0…≈1000.
The parser maintains a **virtual absolute value of 0-127** for each knob:

- One full turn ≈ 0 → 127 (sensitivity adapts to the observed raw position range: ≈1000 / 1024 / 4096)
- Stops at 0 or 127 instead of wrapping
- A built-in dead zone for electrical jitter (±1 raw position change ignored) plus an output hysteresis of 0.75 keep the value from flickering back and forth at rest

Event indices: 0-7 are the knobs below the displays (left → right), 8 = MIC IN, 9 = headphones, 10 = master volume.

### Aligning the Initial Value

Because these are relative encoders, align the virtual value first when taking over an existing quantity (system volume, a parameter); otherwise the first touch makes it jump:

```swift
hid.setKnobValue(0, Int(currentVolume * 127))
```

``MK3HIDEngine/knobValues`` can be read at any time. Virtual values reset to 64 after a disconnect and reconnect.

### Only Need Relative Deltas?

Subscribe to `knobAbsolute` and take the difference from the previous value, or maintain the state yourself with ``MK3InputParser``.

## 4D Encoder

The hardware reports a 4-bit wrapping counter (0-15, **incrementing clockwise**). The parser takes the shortest path mod 16 to get the actual step count and emits **one** ``MK3Event/encoder(_:)`` **per detent** (`+1` clockwise / `-1` counter-clockwise).
On fast turns a single report can jump 2-3 detents; the parser emits the matching number of ±1 events, so no steps are dropped. Push, four-way tilt, and touch are reported as ``MK3Button`` events.

> Tip: To confirm the direction is right, run `swift run MK3KitDemo` and turn the 4D encoder clockwise: the white cursor on the touch strip should move right and the log should print `4D +`.

## Touch Strip

The hardware reports the position of the first touch point, and the range does **not** span the full 0-1024 (there is a margin at each end). The parser calibrates min/max dynamically (initially [60, 960], widening automatically when more extreme values appear),
then normalizes and outputs 14-bit values (0-16383), ready to use directly as pitch bend or a normalized position. Lifting the finger emits `strip(nil)`; if you want the value to return to center on release, substitute a center value yourself when you receive nil.
Jitter within ±3 raw position units is ignored.

## Consuming Reports Directly

If you already have an HID transport stack (hidapi, libusb, another framework), you can use ``MK3InputParser`` on its own:

```swift
var parser = MK3InputParser()
// bytes may or may not include the reportID prefix; detected by length
let events = parser.parse(reportID: 0x01, bytes: bytes)
```

It is a pure value type with no IOKit dependency and no thread affinity. For the report layout, see <doc:Protocol>.
