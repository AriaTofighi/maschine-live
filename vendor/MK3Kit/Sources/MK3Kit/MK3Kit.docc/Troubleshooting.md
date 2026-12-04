# Troubleshooting

Look up problems by symptom. Within each section, causes are listed from most to least likely.

**English** | [简体中文](https://github.com/chaoyi-ai/MK3Kit/blob/main/Documentation/zh-CN/Troubleshooting.md)

## LEDs Stay Dark

Writes report success but every LED stays dark. Check, in order:

1. **Input Monitoring permission** — Is `MK3InputMonitoringAccess.current` equal to `.granted`? If not, enable it in System Settings (<doc:Permissions>).
2. **How the app is launched** — Are you running the binary directly from a terminal? Launch with `open App.app` instead.
3. **Just rebuilt** — Turn the app's Input Monitoring switch off and back on in System Settings, then relaunch the app.
4. **Your own transport stack** — Does the SetReport buffer include the reportID prefix? It must be 63 / 42 bytes, not 62 / 41.
5. Are both values in `hid.lastPushResults` 0 (`kIOReturnSuccess`)? Look up nonzero values as IOReturn codes: `0xE00002E2` notPermitted (permission), `0xE00002C0` noDevice / `0xE00002D9` notAttached (device not present), `0xE00002C5` exclusiveAccess (claimed exclusively by another process).
6. Are you using the `dim` (0) brightness level? It is invisible in daylight; use `dimFlash` or higher.

> Note: Once the MK3's power-on animation finishes, all LEDs are **off by design**. "White light when plugged in" is not its default state.

## No Events or Missing Events

1. Again, Input Monitoring permission (when it is denied, reports may stop arriving).
2. Did you receive `onConnected(true)`? If not, matching failed: is another MK3 already claimed? Are the VID/PID correct (MK3 = 0x17CC:0x1600; the MK3 is not a Mikro or Jam)?
3. Buttons "stuck down" (press without release) → if you use IOKit yourself: is your input callback buffer an escaping pointer? See <doc:Protocol>.
4. Buttons work but pads don't → check the length test for 0x02 reports; `MK3InputParser.parse(reportID:bytes:)` accepts buffers with or without the id.
5. `MK3Log.verbose = true` (or the environment variable `MK3KIT_LOG=1`) logs every event and the length of the first report of each type.

## Knob Oddities

| Symptom | Cause / fix |
|---|---|
| Value jumps elsewhere as soon as you touch the knob | The relative encoder's virtual value is not aligned → `hid.setKnobValue(i, currentValue)` |
| Can't reach 0 / 127 | Older versions computed the range incorrectly; in the current SDK one full turn ≈ the full range. If you still can't reach the end, file an issue and attach a log captured with `MK3KIT_LOG=1` |
| Value jitters while the knob is at rest | A dead zone is built in; if it still jitters, the electrical noise exceeds ±1, so file an issue |
| No events from the small top knobs | Their indices are 8 / 9 / 10, not 0-7 |

## Displays Stay Black

1. Is `display.status` `.busy(…)`? Check `display.lastError`:
   - ``MK3DisplayError/exclusivelyOwned(owner:)`` → `pkill -f NIHostIntegrationAgent; pkill -f NIHardwareAgent`, then wait a few seconds for the automatic retry (with `autoRetryInterval` enabled) or call `claim()` manually
   - ``MK3DisplayError/interfaceNotFound`` → the device is not plugged in, or was just plugged in and is still enumerating; retry shortly
2. `.connected` but nothing on screen → did you call `send`? Calls to `send` before `.connected` are dropped (not buffered); redraw once in the status callback.
3. Something is drawn but the colors are wrong (red and blue swapped, or a color cast) → set `bigEndian: false`, then call `invalidateCache()`.
4. The display is stuck on old content → the SDK skips frames when nothing has changed; make sure your rendering input really changed, or call `invalidateCache()`.
5. Black after unplugging and replugging → `release()`, then `claim()` again; the NI background agents grab the interface again at the moment of insertion.

## Crashes

| Stack | Cause |
|---|---|
| `IOHIDDeviceInputReportApplier` → dangling pointer | The engine object was deallocated during a callback. Keep the engine alive until the app exits, and release it on the main thread |
| `IOUSBHostPipe sendIORequest` never returns | When creating `IOUSBHostInterface` yourself, you passed the same queue you send requests on → pass nil |
| `precondition` on pixel length | `pixels565` must be exactly 261120 bytes |

## Performance

- Event floods (hundreds of tiny knob movements per second) are already debounced in the parser; if your UI still stutters, check whether every event triggers a full-window redraw.
- Display `send` never builds a backlog (only the latest frame per display is kept), but **rendering** runs on your thread: move CoreGraphics drawing to a background queue.
- LED `push` skips frames identical to the previous one; quantizing animation phases greatly reduces the number of writes.

## Still Stuck

Set `MK3KIT_LOG=1` and attach the log lines starting with `MK3Kit:` from Console (first-report lengths, permission state, first LED write results, display interface errors). The log messages are currently in Chinese.
