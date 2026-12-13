# Hardware Protocol Reference

Everything known about talking to the Maschine MK3 directly over USB: HID reports, LED addresses, display transfers, and IOKit pitfalls.

**English** | [简体中文](https://github.com/chaoyi-ai/MK3Kit/blob/main/Documentation/zh-CN/Protocol.md)

## Device

| Item | Value |
|---|---|
| Vendor ID | `0x17CC` (Native Instruments) |
| Product ID | `0x1600` |
| HID interface | Matching by VID/PID with IOHIDManager is sufficient |
| Display interface | USB interface **5** (class 255 / subclass 189), bulk OUT endpoint address **4** |

Sources: [ni-controllers-lib](https://github.com/asutherland/ni-controllers-lib) `maschine_mk3_config.json` / `tests/mk3_display.js`,
and the [cabl](https://github.com/shaduzlabs/cabl) palette. All ranges and addresses below were re-checked on real hardware (macOS 26).

## Input Report 0x01 (41-byte raw payload)

Byte offsets count from the start of a **buffer that includes the report ID** (offset 0 = 0x01).

| Offset | Contents |
|---|---|
| 1-10 | Button bitmap, 80 bits; button number = (offset-1)×8 + bit |
| 11 | Low 4 bits: 4D encoder cyclic counter, 0-15 |
| 12-27 | The eight knobs below the displays (1-8), 16-bit LE each, wrapping raw position (≈ 0-999 on real hardware) |
| 30-31 | Touch strip first-contact position, 16-bit LE; 0 = no touch, valid range ≈ 60-960 |
| 36-41 | The three small top knobs (MIC IN, headphones, master volume), same format as the knobs |

Bits known **not** to be buttons: 1.1 = pedal plugged in, 5.0 = microphone plugged in (filtered out by the parser).

## Input Report 0x02 (63-byte raw payload)

Each report holds up to 21 three-byte entries in the format `[pad number, event flags (high 4 bits) | pressure high 4 bits, pressure low 8 bits]`. After the first entry, only an all-zero triplet ends the list. Pad 0 can follow other pads when its flags or pressure are nonzero.
Pad numbers are 0-15; HID index 0 = top left, row by row. Pressure is 12-bit, with a threshold of 256.

## Button Numbers and LED Addresses

Columns: `case` is the ``MK3Button`` case; `rawValue` is `MK3Button.rawValue`; `byte.bit` is the bit position in input report 0x01; `Control` is an English description of the control; `LED` is the byte offset in output report 0x80, counting the report ID ("white" = single-color, 0-63; "indexed" = color group × 4 + brightness). Descriptive `MK3Button.name` values (4D encoder, display buttons, knob touches, page arrows) are currently in Chinese at runtime; use `MK3Button.identifier` for stable English keys.
Generated from Sources/MK3Kit/MK3Button.swift by `python3 Scripts/docs.py tables`; `DocConsistencyTests` fails if it drifts.

<!-- BEGIN GENERATED: button-table (python3 Scripts/docs.py tables) -->

| case | rawValue | byte.bit | Control | LED |
|---|---|---|---|---|
| `navPush` | 0 | 1.0 | 4D push | — |
| `navUp` | 2 | 1.2 | 4D up | indexed @59 |
| `navRight` | 3 | 1.3 | 4D right | indexed @61 |
| `navDown` | 4 | 1.4 | 4D down | indexed @62 |
| `navLeft` | 5 | 1.5 | 4D left | indexed @60 |
| `shift` | 6 | 1.6 | SHIFT | white @45 |
| `d8` | 7 | 1.7 | Display button 8 | white @20 |
| `g1` | 8 | 2.0 | GROUP A | indexed @30 |
| `g2` | 9 | 2.1 | GROUP B | indexed @31 |
| `g3` | 10 | 2.2 | GROUP C | indexed @32 |
| `g4` | 11 | 2.3 | GROUP D | indexed @33 |
| `g5` | 12 | 2.4 | GROUP E | indexed @34 |
| `g6` | 13 | 2.5 | GROUP F | indexed @35 |
| `g7` | 14 | 2.6 | GROUP G | indexed @36 |
| `g8` | 15 | 2.7 | GROUP H | indexed @37 |
| `notes` | 16 | 3.0 | NOTES | white @29 |
| `volume` | 17 | 3.1 | VOLUME | white @21 |
| `swing` | 18 | 3.2 | SWING | white @22 |
| `tempo` | 19 | 3.3 | TEMPO | white @24 |
| `noteRepeat` | 20 | 3.4 | NOTE REPEAT | white @23 |
| `lock` | 21 | 3.5 | LOCK | white @25 |
| `padMode` | 24 | 4.0 | PAD MODE | white @47 |
| `keyboard` | 25 | 4.1 | KEYBOARD | white @48 |
| `chords` | 26 | 4.2 | CHORDS | white @49 |
| `step` | 27 | 4.3 | STEP | white @50 |
| `fixedVel` | 28 | 4.4 | FIXED VEL | white @46 |
| `scene` | 29 | 4.5 | SCENE | white @51 |
| `pattern` | 30 | 4.6 | PATTERN | white @52 |
| `events` | 31 | 4.7 | EVENTS | white @53 |
| `variation` | 33 | 5.1 | VARIATION | white @54 |
| `duplicate` | 34 | 5.2 | DUPLICATE | white @55 |
| `select` | 35 | 5.3 | SELECT | white @56 |
| `solo` | 36 | 5.4 | SOLO | white @57 |
| `mute` | 37 | 5.5 | MUTE | white @58 |
| `pitch` | 38 | 5.6 | PITCH | white @26 |
| `mod` | 39 | 5.7 | MOD | white @27 |
| `performFX` | 40 | 6.0 | PERFORM FX | white @28 |
| `restart` | 41 | 6.1 | RESTART | white @38 |
| `erase` | 42 | 6.2 | ERASE | white @39 |
| `tap` | 43 | 6.3 | TAP | white @40 |
| `follow` | 44 | 6.4 | FOLLOW | white @41 |
| `play` | 45 | 6.5 | PLAY | white @42 |
| `rec` | 46 | 6.6 | REC | white @43 |
| `stop` | 47 | 6.7 | STOP | white @44 |
| `macroSet` | 48 | 7.0 | MACRO | white @12 |
| `settings` | 49 | 7.1 | SETTINGS | white @10 |
| `arrowRight` | 50 | 7.2 | ▶ (page right) | white @8 |
| `sampling` | 51 | 7.3 | SAMPLING | indexed @6 |
| `mixer` | 52 | 7.4 | MIXER | — |
| `plugin` | 53 | 7.5 | PLUG-IN | white @2 |
| `channelMidi` | 56 | 8.0 | CHANNEL/MIDI | white @1 |
| `arranger` | 57 | 8.1 | ARRANGER | white @3 |
| `browser` | 58 | 8.2 | BROWSER | white @4 |
| `arrowLeft` | 59 | 8.3 | ◀ (page left) | white @7 |
| `fileSave` | 60 | 8.4 | FILE/SAVE | white @9 |
| `auto` | 61 | 8.5 | AUTO | white @11 |
| `d1` | 64 | 9.0 | Display button 1 | white @13 |
| `d2` | 65 | 9.1 | Display button 2 | white @14 |
| `d3` | 66 | 9.2 | Display button 3 | white @15 |
| `d4` | 67 | 9.3 | Display button 4 | white @16 |
| `d5` | 68 | 9.4 | Display button 5 | white @17 |
| `d6` | 69 | 9.5 | Display button 6 | white @18 |
| `d7` | 70 | 9.6 | Display button 7 | white @19 |
| `navTouch` | 71 | 9.7 | 4D touch | — |
| `knobTouch8` | 72 | 10.0 | Knob 8 touch | — |
| `knobTouch7` | 73 | 10.1 | Knob 7 touch | — |
| `knobTouch6` | 74 | 10.2 | Knob 6 touch | — |
| `knobTouch5` | 75 | 10.3 | Knob 5 touch | — |
| `knobTouch4` | 76 | 10.4 | Knob 4 touch | — |
| `knobTouch3` | 77 | 10.5 | Knob 3 touch | — |
| `knobTouch2` | 78 | 10.6 | Knob 2 touch | — |
| `knobTouch1` | 79 | 10.7 | Knob 1 touch | — |

<!-- END GENERATED: button-table -->

## Output Report 0x80: Button LEDs (62-byte payload)

Offsets 1-62 (counting the report ID): white buttons take a brightness of 0-63; indexed-color buttons (GROUP A-H @30-37, SAMPLING @6, the four 4D directions @59-62) take `color group×4+brightness`.
The LED column of the table above gives the addresses.

## Output Report 0x81: Touch Strip + Pads (41-byte payload)

| Offset (including ID) | Contents |
|---|---|
| 1-25 | Touch strip LEDs 1-25 (left to right), indexed color |
| 26-41 | Pads 1-16 (HID order, starting top left), indexed color |

Indexed color = color group (0-17) × 4 + brightness (0-3); see <doc:LEDs> for the palette.

> Warning: **The SetReport buffer must include the report ID prefix**: `IOHIDDeviceSetReport(dev, Output, 0x80, [0x80]+62B, 63)`. This matches hidapi's `mac/hid.c set_report`, which strips the first byte only when id == 0. A raw payload returns success on macOS 26 but has no effect.

## Display Transfer Packet

One bulk transfer per display, `16 + 4 + 261120 + 8` bytes:

```
84 00 DD 60  00 00 00 00   XX XX YY YY  WW WW HH HH   ; DD = display 0/1; x y w h 16-bit BE (full screen: 0 0 480 272)
00 HH HH HH                                            ; command 0x00 + half the pixel count, 24-bit BE (full screen: 65280 = 00 FF 00)
<RGB565 pixels, 480×272×2 bytes>
03 00 00 00                                            ; blit
40 00 00 00                                            ; end
```

RGB565 is big-endian (high byte first). A full screen takes a single `IOUSBHostPipe.sendIORequest` (both displays run smoothly at 8 fps on real hardware; per-frame time has not been precisely measured and is estimated at around 10 ms).
Region refresh (x/y/w/h other than full screen) is supported by the protocol but neither implemented in the SDK nor verified.

## IOKit Field Notes

Learned the hard way on real hardware, written down so nobody has to learn them again:

- **The input callback buffer must stay allocated**: IOKit keeps writing into the buffer passed to `IOHIDDeviceRegisterInputReportCallback`,
  so a pointer escaped from `Array.withUnsafeMutableBufferPointer` is undefined behavior, showing up as dropped events or buttons that never release. The SDK keeps a buffer from `UnsafeMutablePointer.allocate` alive.
- **Whether the callback buffer includes the report ID is not guaranteed**: decide by length (0x01 raw 41 / 0x02 raw 63), never by the first byte (it collides with button bits).
- **`IOUSBHostInterface.__createMatchingDictionary` does not match interface 5 on macOS 26**: enumerating manually with `IOServiceMatching("IOUSBHostInterface")`
  and filtering by `idVendor / idProduct / bInterfaceNumber` is reliable.
- **Pass nil as the queue to `IOUSBHostInterface(__ioService:options:queue:)`**: using the same queue that sends the synchronous `sendIORequest` deadlocks (the completion callback never arrives).
- **Who holds the interface**: the ioreg property `UsbExclusiveOwner` gives `pid N, ProcessName` directly.
- **Button baseline** — The engine requests input report 0x01 on each connection before registering callbacks. A complete 41-byte payload with or without its report ID seeds the parser. If unavailable, the parser uses the first incoming 0x01 report.
- **The knob range is not the documented 4096**: on real hardware it is ≈ 0-999, wrapping; the SDK adapts automatically.
- **The touch strip does not span the full 0-1024**: it is calibrated dynamically.
- The MK3 plays a boot light animation at power-on, after which **all LEDs are off, with no standby glow**; any white light that appears "as soon as it is plugged in" was written by some host.
