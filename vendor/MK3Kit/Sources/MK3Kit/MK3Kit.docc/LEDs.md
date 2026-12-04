# LED Feedback

The whole-frame write model, the palette, brightness semantics, and notes for bringing your own transport.

**English** | [简体中文](https://github.com/chaoyi-ai/MK3Kit/blob/main/Documentation/zh-CN/LEDs.md)

## Model: Whole-Frame Writes

``MK3LEDFrame`` describes the LED state of the **entire device** (62 bytes of buttons + 25 bytes of touch strip + 16 bytes of pads). Each time, you build a complete frame and pass it to
``MK3HIDEngine/push(frame:)``. The SDK compares it with the previous frame and leaves USB untouched if nothing changed. As a result:

- You don't need to compute diffs; just build each frame from scratch with `MK3LEDFrame()`
- You can call it from a timer on every frame (≤ 25 fps recommended; one frame every 40 ms runs smoothly on real hardware)
- `push` is thread-safe; while no device is connected it is silently ignored, and after connection your next frame is written in full

```swift
func compose() -> MK3LEDFrame {
    var f = MK3LEDFrame()
    for i in 0..<16 { f.setPad(i, color: palette[i % 8], brightness: held.contains(i) ? .flash : .dimFlash) }
    f.setAllStrip(color: .cyan, brightness: .dim)
    f.setStripLED(cursor, color: .white, brightness: .flash)
    f.setIndexedButton(.g1, color: .green, brightness: .bright)
    f.setWhiteButton(.play, brightness: playing ? 63 : 8)
    return f
}
```

To turn everything off: `hid.push(frame: .off)`. Disconnecting does not turn the LEDs off automatically (the device keeps its last state); if you want the LEDs off before quitting, push an `.off` frame yourself.

## Two Kinds of LEDs

| Kind | Location | Value | API |
|---|---|---|---|
| **White (single-color)** | Most function buttons, display buttons 1-8, transport buttons | Brightness 0-63 | ``MK3LEDFrame/setWhiteButton(_:brightness:)`` |
| **RGB indexed color** | 16 pads, 25-segment touch strip, GROUP A-H, SAMPLING, 4D encoder's four directions | Color group 0-17 × brightness 0-3 | ``MK3LEDFrame/setPad(_:color:brightness:)`` and others |

``MK3Button/ledKind`` tells you which kind a button has (or that it has no LED); ``MK3LEDFrame/setButton(_:color:brightness:)`` handles both kinds automatically.
Calling a setter that doesn't match the button's LED kind is ignored; it never writes to the wrong address.

## Palette

Indexed color byte = **color group × 4 + brightness**. There are 18 color groups (``MK3ColorGroup``, names follow cabl; the "Appearance" column is an approximate by-eye description, and adjacent groups look similar):

| Value | Color group | Appearance | Value | Color group | Appearance |
|---|---|---|---|---|---|
| 0 | `off` | off | 9 | `cyan` | cyan |
| 1 | `red` | red | 10 | `turquoise` | sky blue |
| 2 | `orange` | orange-red | 11 | `blue` | blue |
| 3 | `lightOrange` | orange | 12 | `plum` | violet |
| 4 | `warmYellow` | yellow | 13 | `violet` | purple |
| 5 | `yellow` | yellow-green | 14 | `purple` | magenta |
| 6 | `lime` | lime | 15 | `magenta` | pink |
| 7 | `green` | green | 16 | `fuchsia` | warm red |
| 8 | `mint` | mint | 17 | `white` | white |

Brightness ``MK3Brightness`` (NI's official semantics):

| Value | Name | Use |
|---|---|---|
| 0 | `dim` | Nearly invisible in daylight; ambience only |
| 1 | `dimFlash` | Minimum for a steady "on" state |
| 2 | `bright` | Steady "on" |
| 3 | `flash` | Trigger feedback (washed toward white) |

> Tip: For a steady "on" state use at least `dimFlash`; with `dim`, the color is barely visible indoors during the day.

Int-based APIs (`colorGroup: Int, brightness: Int`) are also available; out-of-range values are clamped automatically.

## Timing and Animation

- An LED animation is just "a timer + re-compose every frame": the SDK skips the write when a frame's contents haven't changed, so quantizing the animation phase into steps (say, one step per 0.1 s) saves a lot of writes
- A typical trigger-feedback pattern: record a timestamp on press, and in `compose()` use `flash` while `now - t < 0.3s`
- Writing one frame = two synchronous `IOHIDDeviceSetReport` calls (63 + 42 bytes); 25 fps pushes are fine on real hardware (not precisely timed)

## Bringing Your Own Transport?

``MK3LEDFrame/report80`` / ``MK3LEDFrame/report81`` give the complete reports **including the report-ID prefix** (63 / 42 bytes). With IOKit:

```swift
IOHIDDeviceSetReport(dev, kIOHIDReportTypeOutput, 0x80, report80, 63)   // Buffer includes the 0x80 prefix; still pass the ID argument
```

> Warning: The buffer **must include the report-ID prefix** (matching hidapi's `mac/hid.c`). Passing bare 62 / 41-byte payloads has no effect on macOS 26: the call returns success, but the LEDs stay dark. This was one of the two things that took a whole night of debugging to find (the other is <doc:Permissions>).
