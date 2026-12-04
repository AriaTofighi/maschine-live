# Getting Started

Go from zero to "hit a pad, see it light up" in five minutes.

**English** | [简体中文](https://github.com/chaoyi-ai/MK3Kit/blob/main/Documentation/zh-CN/GettingStarted.md)

## Requirements

- macOS 14 Sonoma or later (verified on real hardware with macOS 26)
- Xcode 26 (tested) / command-line Swift 5.9+; Xcode 16 should work but is unverified
- A Maschine MK3 connected directly over USB (no NI software needed; having NI software installed is fine too, see <doc:Displays>)

## Installation

### Swift Package Manager

```swift
// Package.swift
let package = Package(
    name: "YourApp",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/chaoyi-ai/MK3Kit.git", from: "0.1.0"),
        // Or a local path: .package(path: "../MK3Kit")
    ],
    targets: [
        .executableTarget(
            name: "YourApp",
            dependencies: [.product(name: "MK3Kit", package: "MK3Kit")]
        ),
    ]
)
```

### Xcode Project

File → Add Package Dependencies… → enter `https://github.com/chaoyi-ai/MK3Kit` (or choose a folder with **Add Local…**) → add the `MK3Kit` library to your target.

### Copy the Sources

The `MK3Kit/` directory is self-contained: copy it into your repository (or add it as a git submodule) and you're done. There are no third-party dependencies.

## Minimal App

```swift
import MK3Kit

final class Controller {
    let hid = MK3HIDEngine()
    let display = MK3DisplayEngine()

    init() {
        display.autoRetryInterval = 5

        hid.onConnected = { [weak self] connected in
            guard let self else { return }
            if connected {
                self.lightUp()
                // Waiting briefly after HID is ready before claiming the display interface is more reliable
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.display.claim() }
            } else {
                self.display.release()
            }
        }

        hid.onEvent = { [weak self] event in
            switch event {
            case .padDown(let i, _):  self?.flash(pad: i, on: true)
            case .padUp(let i):       self?.flash(pad: i, on: false)
            case .button(.play, true): print("PLAY")
            default: break
            }
        }

        display.onStatus = { [weak self] status in
            guard status == .connected else { return }
            self?.display.send(display: 0) { ctx in
                ctx.setFillColor(red: 0.1, green: 0.1, blue: 0.2, alpha: 1)
                ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 272))
            }
        }

        hid.start()
    }

    private var lit = Set<Int>()
    private func flash(pad: Int, on: Bool) {
        if on { lit.insert(pad) } else { lit.remove(pad) }
        lightUp()
    }

    private func lightUp() {
        var f = MK3LEDFrame()
        for i in 0..<16 { f.setPad(i, color: lit.contains(i) ? .white : .blue, brightness: lit.contains(i) ? .flash : .dimFlash) }
        f.setWhiteButton(.play, brightness: 40)
        hid.push(frame: f)
    }
}
```

Key points:

1. **Keep the engine objects alive** for the lifetime of your app (they deliver callbacks on the main run loop; once released, the callbacks stop)
2. If the device is already plugged in, `hid.start()` calls `onConnected(true)` **immediately**
3. LEDs use a whole-frame write model: each `push` sends the state of the entire device, and the SDK deduplicates for you, so you never compute diffs
4. The display interface requires exclusive access; remember to call `release()` on disconnect

## Run the Demo

```bash
cd MK3Kit && swift run MK3KitDemo
```

The demo prints every event, lights pads as you hit them, runs a cursor along the touch strip as you turn the 4D encoder, and draws a hue bar and a checkerboard on the two displays.
On first run, macOS prompts for Input Monitoring permission (granted to your terminal app); after granting it, **run the demo again**.

## Next Steps

- The hard rules for permissions and launching: <doc:Permissions>
- Event semantics (pad order, knob virtual values, touch strip calibration): <doc:Input>
- The LED model and palette: <doc:LEDs>
- Dual displays and conflicts with NI background agents: <doc:Displays>
