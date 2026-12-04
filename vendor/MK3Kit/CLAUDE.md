# CLAUDE.md — MK3Kit

A quick primer for AI assistants and contributors. After this page you can integrate or modify the SDK correctly; for details, see `Sources/MK3Kit/MK3Kit.docc/`.

## What this is

A native macOS Swift Package for talking directly to the Native Instruments **Maschine MK3** (macOS 14+, no third-party dependencies):
HID input (pads / buttons / knobs / 4D encoder / touch strip), LED feedback, and the two displays (USB bulk). No NI software and no MIDI involved.
The protocol and transport paths are verified on real hardware with macOS 26 (see "Verification Status" in the README: the locking, frame coalescing and automatic retry added after extraction are pending a hardware regression run). The protocol comes from ni-controllers-lib / cabl (MIT). The code originated in the MK3RUN app and was extracted for reuse.

## API surface (3 objects + value types)

```swift
import MK3Kit

let hid = MK3HIDEngine()                 // input + LEDs; callbacks on the main thread
hid.onConnected = { Bool in }            // if the device is already plugged in, called with true right after start()
hid.onEvent     = { MK3Event in }        // .button(MK3Button,Bool) .padDown(i,p) .padUp(i) .padPressure(i,p)
                                         // .knobAbsolute(i,0-127) .encoder(±1) .strip(Int?)
hid.start()  /  hid.stop()
hid.push(frame: MK3LEDFrame)             // whole-frame write, skipped if identical to the last frame; thread-safe; silently ignored when disconnected
hid.setKnobValue(i, v) / hid.knobValues  // knobs are relative encoders; align before taking over an existing value

var f = MK3LEDFrame()                    // Equatable value type, .off = all LEDs off
f.setPad(0..15, color: MK3ColorGroup, brightness: MK3Brightness)      // or colorGroup:Int 0-17, brightness:Int 0-3
f.setStripLED(0..24, …) / setAllPads / setAllStrip
f.setWhiteButton(.play, brightness: 0...63)                            // white (single-color) buttons
f.setIndexedButton(.g1, color:brightness:)                            // GROUP A-H / SAMPLING / 4D directions
f.setButton(b, color:brightness:)                                     // picks the right call from b.ledKind
f.report80 / f.report81                                               // complete reports including the reportID prefix (63/42 bytes)

let display = MK3DisplayEngine()         // dual displays, exclusive access to USB interface 5
display.autoRetryInterval = 5            // recommended; NI background agents grab the interface the moment the cable is plugged in
display.onStatus = { .off / .connected / .busy(String) }  // display.lastError: MK3DisplayError
display.claim() / release() / invalidateCache()
display.send(display: 0|1, pixels565:)   // keeps only the latest frame per display, skips identical content, any thread
display.send(display:, image: CGImage)   // stretched to 480×272 automatically
display.send(display:) { ctx in … }      // CG canvas, origin at bottom-left

MK3InputMonitoringAccess.current / .request() / .settingsURL   // Input Monitoring TCC
MK3InputParser                            // pure-logic parser, parse(reportID:bytes:) accepts buffers with or without the id
MK3DisplayProtocol                        // fullFrameTransfer / rgba8888ToRGB565 / makeCanvas / rgb565(from:)
MK3Button                                 // 72 buttons; stable rawValue; .name panel label (descriptive ones currently Chinese) .identifier English key; .ledKind .groupIndex .sections
MK3 / MK3Log                              // constants (VID 0x17CC PID 0x1600); MK3KIT_LOG=1 or MK3Log.verbose
```

Typical sequence: `hid.onConnected(true)` → push an LED frame → `display.claim()` 0.8 s later; `onConnected(false)` → `display.release()`.

## Invariants / never change these (all learned the hard way on real hardware)

1. **The LED SetReport buffer must include the reportID prefix** (63/42 bytes, hidapi form). A bare payload returns success but the LEDs stay dark. `MK3HIDEngine.push` and `report80/81` already do this; don't "optimize" it away.
2. **Denied Input Monitoring permission = macOS silently drops HID output**, while the API still returns success. If the LEDs stay dark, check `MK3InputMonitoringAccess.current` first. TCC attributes permission to the responsible process: the app must be launched with `open` or by double-clicking; with `swift run` the permission is recorded against the terminal app; after ad-hoc re-signing, toggle the switch off and on once in System Settings.
3. **The input callback buffer is long-lived** (`UnsafeMutablePointer.allocate`); do not use an escaping Array pointer. Whether the reportID is included in the buffer is decided by **length** (0x01 bare = 41 / 0x02 bare = 63), never by the first byte.
4. **The queue of `IOUSBHostInterface(__ioService:options:queue:)` must be nil**; sharing the queue used for synchronous requests deadlocks. `__createMatchingDictionary` fails to match interface 5 on macOS 26, so you must enumerate manually with `IOServiceMatching("IOUSBHostInterface")` and filter.
5. **Pad HID index 0 = top-left**, row by row (the opposite of NI software, which starts bottom-left). The knob raw position range is ≈ 0-999 and wraps (not 4096); the parser adapts. The touch strip does not reach the full 0-1024 range; it is calibrated dynamically. The first frame only captures the button baseline and emits no events.
6. When the display interface is held exclusively by **NIHostIntegrationAgent / NIHardwareAgent**, `claim` fails: `pkill -f` them. This is unrelated to HID/LEDs.
7. IOUSBHost is used through its `__`-prefixed refined-for-Swift interfaces, tested with Xcode 26 (Xcode 16 unverified); if a different SDK version fails to compile, check these names first.

## Threading model

- `MK3HIDEngine`: IOHIDManager is scheduled on the main RunLoop, callbacks on the main thread; call `start/stop/setKnobValue` on the main thread; `push` from any thread (internal NSLock). Keep the object alive for the app's lifetime and release it on the main thread.
- `MK3DisplayEngine`: USB transfers run on an internal serial queue; `send` from any thread (pending latest frame per display + lock); `onStatus` on the main thread. Rendering runs synchronously on the caller's thread.

## Layout

```
Package.swift            library MK3Kit + executable MK3KitDemo + testTarget MK3KitTests
Sources/MK3Kit/
  MK3.swift              constants, MK3InputMonitoringAccess, MK3Log
  MK3Button.swift        enum + LED address table + sections (after changing the address table, regenerate the Protocol.md tables)
  MK3Event.swift
  MK3InputParser.swift   pure logic, unit-testable
  MK3LEDFrame.swift      + MK3ColorGroup (18) + MK3Brightness (4)
  MK3HIDEngine.swift     IOHIDManager
  MK3DisplayProtocol.swift  display protocol + CG conveniences
  MK3DisplayEngine.swift IOUSBHost
  MK3Kit.docc/           DocC (English): MK3Kit (landing) GettingStarted Permissions Input LEDs Displays Protocol Troubleshooting
Sources/MK3KitDemo/main.swift   swift run MK3KitDemo (needs real hardware; permission is recorded against the terminal)
Tests/MK3KitTests/       32 XCTests (parser / LED layout / display protocol / doc snippet compilation / DocConsistencyTests), no hardware needed
Documentation/zh-CN/     Simplified Chinese mirrors of the DocC articles (GitHub-flavored markdown)
Scripts/docs.py          Protocol button table generator + bilingual doc and source comment checks
README.md (documentation index)  README.zh-CN.md  CHANGELOG.md  CHANGELOG.zh-CN.md  LICENSE (MIT)  CLAUDE.md (this page, English only)
```

## Common commands

```bash
swift build && swift test                              # 32 tests
swift run MK3KitDemo                                   # real-hardware testing; MK3KIT_LOG=1 prints every event
xcodebuild docbuild -scheme MK3Kit -destination 'platform=macOS' -derivedDataPath .dd   # DocC, should produce zero warnings
python3 Scripts/docs.py check                          # bilingual doc parity, links, untranslated text
python3 Scripts/docs.py tables                         # regenerate the 72-button tables in both Protocol.md files
python3 Scripts/docs.py check-sources --base <rev>     # source comments are English, code unchanged vs <rev>
```

## Conventions when changing code

- Every public API is `public` with a `///` doc comment (used directly by DocC); add new public symbols to the Topics in `MK3Kit.docc/MK3Kit.md`
- Keep the protocol layer (Parser / LEDFrame / DisplayProtocol) **free of IOKit, value-typed and unit-testable**; write an XCTest before adding behavior
- Changing `MK3Button` LED addresses / rawValues → regenerate the 72-button tables in both `Protocol.md` files with `python3 Scripts/docs.py tables`; never hand-edit them (`DocConsistencyTests` enforces this)
- Logging goes through `MK3Log.info/debug` with the `MK3Kit:` prefix; don't introduce print
- Record version changes in CHANGELOG (Keep a Changelog format)
- Capabilities not verified on real hardware (such as region refresh or the sandbox) must be explicitly marked "unverified" in the docs; never state them as fact
- Documentation is bilingual: English is the source of truth and the GitHub default. Every doc change updates both languages in the same commit, keeping headings / tables / callouts / code blocks structurally identical, and `python3 Scripts/docs.py check` must pass
- DocC articles use `<doc:Article>` links, double-backtick symbol links and `> Note:` asides; the zh-CN mirrors use relative `.md` links, `Type.member` code spans and `> [!NOTE]` alerts
- Source comments and `///` docs are English; for comment-only or translation changes, `python3 Scripts/docs.py check-sources --base <rev>` verifies this (it also fails on any code change vs `<rev>`)
- Runtime strings (descriptive `MK3Button.name` labels, `sections` names, `MK3Log` lines, error and status messages) are currently Chinese; changing them is a user-visible behavior change, so treat localization as a deliberate API decision

## Common integration needs → approach

| Need | Approach |
|---|---|
| Hit a pad to trigger an action + LED feedback | Record a timestamp on `onEvent .padDown`; a timer composes a frame every 40 ms, use `.flash` when `now-t<0.3`, then `hid.push` |
| Knob controls system volume | `hid.setKnobValue(i, currentVolume*127)`, then subscribe to `.knobAbsolute` |
| Relative deltas instead of absolute values | Diff against the previous knobAbsolute, or use `MK3InputParser` directly |
| Show status on the displays | Build an `Equatable` state struct and render only when it changes → `display.send(display:) { ctx in }`, ≤ 15 fps |
| Existing hidapi/libusb stack | Use only `MK3InputParser` + `MK3LEDFrame.report80/81` + `MK3DisplayProtocol.fullFrameTransfer` |
| Figure out why LEDs stay dark | `MK3InputMonitoringAccess.current`, launch method, `hid.lastPushResults`, whether brightness is dim(0) |
