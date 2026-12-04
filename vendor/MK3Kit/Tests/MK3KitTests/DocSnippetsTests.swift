import XCTest
import CoreGraphics
@testable import MK3Kit

/// Ensures the sample code in the documentation compiles.
///
/// Mirrors the "Minimal App" section of GettingStarted.md; update this file whenever
/// that section changes. It never actually calls `start()` (test machines have no
/// device or permissions), so it only verifies the shape of the API.
final class DocSnippetsTests: XCTestCase {

    // === Verbatim copy of the "Minimal App" section of GettingStarted.md (print calls removed) ===
    final class Controller {
        let hid = MK3HIDEngine()
        let display = MK3DisplayEngine()

        init() {
            display.autoRetryInterval = 5

            hid.onConnected = { [weak self] connected in
                guard let self else { return }
                if connected {
                    self.lightUp()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.display.claim() }
                } else {
                    self.display.release()
                }
            }

            hid.onEvent = { [weak self] event in
                switch event {
                case .padDown(let i, _):  self?.flash(pad: i, on: true)
                case .padUp(let i):       self?.flash(pad: i, on: false)
                case .button(.play, true): break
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
            // hid.start()  — not started in tests
        }

        private var lit = Set<Int>()
        private func flash(pad: Int, on: Bool) {
            if on { lit.insert(pad) } else { lit.remove(pad) }
            lightUp()
        }

        func lightUp() {
            var f = MK3LEDFrame()
            for i in 0..<16 { f.setPad(i, color: lit.contains(i) ? .white : .blue, brightness: lit.contains(i) ? .flash : .dimFlash) }
            f.setWhiteButton(.play, brightness: 40)
            hid.push(frame: f)
        }
    }

    func testGettingStartedSnippetCompilesAndRuns() {
        let c = Controller()
        c.lightUp()                         // Not connected: silently ignored, no crash
        XCTAssertEqual(c.hid.pushCount, 0)
        XCTAssertFalse(c.hid.isConnected)
        XCTAssertEqual(c.display.status, .off)
        c.display.send(display: 1, pixels565: [UInt8](repeating: 0, count: MK3DisplayProtocol.payloadBytes))  // Not claimed: dropped
    }

    // === API shapes used in the README "Quick Start" section and CLAUDE.md ===
    func testReadmeAPISurface() {
        let hid = MK3HIDEngine()
        var f = MK3LEDFrame()
        f.setPad(0, color: .magenta, brightness: .bright)
        f.setWhiteButton(.play, brightness: 40)
        f.setIndexedButton(.g1, color: .green, brightness: .flash)
        f.setButton(.navUp, color: .cyan, brightness: .bright)
        f.setAllStrip(color: .cyan, brightness: .dim)
        hid.push(frame: f)
        hid.setKnobValue(0, 30)
        XCTAssertEqual(hid.knobValues[0], 30)
        _ = MK3InputMonitoringAccess.current
        _ = MK3InputMonitoringAccess.settingsURL
        _ = MK3DisplayEngine.currentExclusiveOwner()
        _ = MK3Button.play.identifier
        _ = MK3Button.sections.map(\.name)
        _ = MK3Button.groups
        let img = MK3DisplayProtocol.makeCanvas().makeImage()!
        XCTAssertEqual(MK3DisplayProtocol.rgb565(from: img).count, MK3DisplayProtocol.payloadBytes)
        XCTAssertEqual(f.report80.count, 63)
        XCTAssertEqual(f.report81.count, 42)
    }
}
