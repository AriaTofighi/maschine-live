# Displays

Exclusive-access lifecycle, conflicts with NI background agents, drawing, and performance.

**English** | [简体中文](https://github.com/chaoyi-ai/MK3Kit/blob/main/Documentation/zh-CN/Displays.md)

## Lifecycle

The displays don't use HID; they use the bulk endpoint on USB interface 5, which requires **exclusive access** to that interface. The ``MK3DisplayEngine`` state machine:

```
off ──claim()──▶ connected ──transfer error/unplug──▶ busy ──autoRetry──▶ connected
  ▲                 │                                     │
  └──── release() ──┴──────────────── release() ──────────┘
```

```swift
let display = MK3DisplayEngine()
display.autoRetryInterval = 5
display.onStatus = { status in
    switch status {
    case .connected:      redraw()
    case .busy(let why):  showBanner(why)          // display.lastError holds the structured error
    case .off:            break
    }
}
```

Recommended timing: after `hid.onConnected(true)`, wait ~0.8 s before calling `claim()` (right after device enumeration the interface is occasionally not ready yet);
call `release()` on `hid.onConnected(false)`.

## NI Background Agents Claiming the Displays

Once any NI software is installed, launchd starts **NIHostIntegrationAgent** (and sometimes NIHardwareAgent) when the MK3 is plugged in, and it claims interface 5 exclusively.
In that case `claim()` yields `.busy("屏幕被 NI 后台占用(NIHostIntegrationAgent)")` (the `.busy` message text and `MK3DisplayError` descriptions are currently in Chinese; match on the `MK3DisplayError` case if you need stable handling), and ``MK3DisplayEngine/lastError`` is
``MK3DisplayError/exclusivelyOwned(owner:)``.

To free the interface:

```bash
pkill -f NIHostIntegrationAgent; pkill -f NIHardwareAgent
```

They don't respawn immediately (they come back after a reboot or when NI software is opened). With `autoRetryInterval` enabled, the engine takes over automatically within a few seconds of the user running pkill.
``MK3DisplayEngine/currentExclusiveOwner()`` lets you check who holds the interface before calling claim.

HID input and LEDs are **not affected** by interface 5 being claimed.

## Drawing

Each display is 480 × 272, RGB565. There are three ways to feed it:

```swift
// 1. Draw in a closure: the SDK hands you an sRGB canvas (CoreGraphics coordinates, origin at bottom-left)
display.send(display: 0) { ctx in
    ctx.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 272))
    // Converting from a top-left origin: y_cg = 272 - y_top - height
}

// 2. Any CGImage, automatically stretched to fill
display.send(display: 1, image: cgImage)

// 3. Your own precomputed RGB565 byte stream (must be exactly 261120 bytes)
display.send(display: 1, pixels565: bytes)
```

- The canvas has **antialiasing off** by default (good for pixel-art styles and bitmap fonts); pass `antialias: true` for smooth rendering
- Draw text with CoreText (`CTLineDraw`) directly into ctx; NSAttributedString works too
- To reuse one canvas and avoid a per-frame allocation: get it once with ``MK3DisplayProtocol/makeCanvas(antialias:)``, draw into it repeatedly, then call ``MK3DisplayProtocol/rgb565(from:bigEndian:)``

### Byte Order

Real hardware is big-endian (the default). If the image shows **red and blue swapped or odd colors**, pass `bigEndian: false`; after switching, call ``MK3DisplayEngine/invalidateCache()`` once to force a resend.

## Performance

- A full frame for one display is 261 KB; ~5 ms in theory over USB 2.0 high speed, estimated on the order of 10 ms in practice (not precisely measured; 8 fps on both displays is smooth on real hardware)
- ``MK3DisplayEngine/send(display:pixels565:)`` **keeps only the latest frame per display**: you can call it every frame, and intermediate frames that can't be sent in time are dropped automatically instead of piling up
- Content identical to the previous frame is skipped automatically, so "don't redraw if the state hasn't changed" comes naturally: model the display's input as an `Equatable` state struct and return early when the state is equal
- 8 fps is more than enough for dashboard-style screens; for animation, ≤ 15 fps is recommended
- Rendering (CoreGraphics + RGB565 conversion) runs synchronously on the calling thread, so do heavy drawing on a background queue before calling `send`

## Just the Protocol?

``MK3DisplayProtocol/fullFrameTransfer(display:pixels565:)`` produces the complete USB transfer packets, so you can drive libusb yourself. See <doc:Protocol> for the layout.
