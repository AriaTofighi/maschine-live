import Foundation
import CoreGraphics
import MK3Kit

// MK3KitDemo: plug in an MK3 and run `swift run MK3KitDemo`.
//   · Prints every input event.
//   · A pad lights up while it is pressed (color group = pad index % 16) and turns
//     off on release; GROUP A-H stay lit in eight colors.
//   · Turning the 4D encoder moves a cursor along the touch strip.
//   · The left display shows a hue gradient, the right display a 4×4 grid whose
//     cells highlight as the matching pads are pressed.
//
// ⚠ When run from a terminal, the Input Monitoring permission is attributed to the
//   terminal app (Terminal / iTerm / VS Code…). macOS prompts on first launch;
//   run the demo again after granting access. If the LEDs stay dark, check
//   `MK3InputMonitoringAccess.current` first.

MK3Log.verbose = true

let hid = MK3HIDEngine()
let display = MK3DisplayEngine()

var frame = MK3LEDFrame()
var cursor = 12
var litPads = Set<Int>()

func redrawLEDs() {
    var f = MK3LEDFrame()
    for (i, g) in MK3Button.groups.enumerated() {
        f.setIndexedButton(g, colorGroup: 1 + i * 2, brightness: 1)
    }
    for i in 0..<16 where litPads.contains(i) {
        f.setPad(i, colorGroup: 1 + (i % 16), brightness: 3)
    }
    f.setStripLED(cursor, color: .white, brightness: .flash)
    f.setWhiteButton(.play, brightness: 40)
    hid.push(frame: f)
}

func redrawScreens() {
    // Left display: horizontal hue gradient
    display.send(display: 0) { ctx in
        for x in 0..<MK3DisplayProtocol.width {
            let hue = CGFloat(x) / CGFloat(MK3DisplayProtocol.width)
            let (r, g, b) = hsv(hue, 1, 1)
            ctx.setFillColor(red: r, green: g, blue: b, alpha: 1)
            ctx.fill(CGRect(x: x, y: 0, width: 1, height: MK3DisplayProtocol.height))
        }
    }
    // Right display: 4×4 grid, cells of pressed pads highlighted
    display.send(display: 1) { ctx in
        ctx.setFillColor(red: 0.05, green: 0.05, blue: 0.08, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 272))
        let cell = 60, gap = 6, ox = 8, oyTop = 8
        for row in 0..<4 {
            for col in 0..<4 {
                let idx = row * 4 + col
                let lit = litPads.contains(idx)
                ctx.setFillColor(red: lit ? 1 : 0.2, green: lit ? 0.3 : 0.2, blue: lit ? 0.6 : 0.25, alpha: 1)
                // The CG origin is bottom-left; convert from a top-based offset
                let yTop = oyTop + row * (cell + gap)
                ctx.fill(CGRect(x: ox + col * (cell + gap), y: 272 - yTop - cell, width: cell, height: cell))
            }
        }
    }
}

func hsv(_ h: CGFloat, _ s: CGFloat, _ v: CGFloat) -> (CGFloat, CGFloat, CGFloat) {
    let i = Int(h * 6) % 6
    let f = h * 6 - CGFloat(Int(h * 6))
    let p = v * (1 - s), q = v * (1 - f * s), t = v * (1 - (1 - f) * s)
    switch i {
    case 0: return (v, t, p)
    case 1: return (q, v, p)
    case 2: return (p, v, t)
    case 3: return (p, q, v)
    case 4: return (t, p, v)
    default: return (v, p, q)
    }
}

hid.onConnected = { connected in
    print(connected ? "✅ MK3 connected" : "⛔️ MK3 disconnected")
    if connected {
        redrawLEDs()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { display.claim() }
    } else {
        display.release()
    }
}

hid.onEvent = { event in
    print("  ", event)
    switch event {
    case .padDown(let i, _):
        litPads.insert(i); redrawLEDs(); redrawScreens()
    case .padUp(let i):
        litPads.remove(i); redrawLEDs(); redrawScreens()
    case .encoder(let d):
        cursor = max(0, min(24, cursor + d)); redrawLEDs()
    default:
        break
    }
}

display.onStatus = { status in
    print("🖥 Display status:", status)
    if status == .connected { redrawScreens() }
}

print("MK3KitDemo — Input Monitoring access: \(MK3InputMonitoringAccess.current)")
if let owner = MK3DisplayEngine.currentExclusiveOwner() {
    print("⚠ The display interface is currently claimed by \(owner) (pkill -f NIHostIntegrationAgent; pkill -f NIHardwareAgent)")
}
print("Waiting for the device… (Ctrl-C to quit)")
hid.start()
RunLoop.main.run()
