import Foundation
import ControlLink
import MK3Kit

/// The HID run loop owns IOKit registrations until teardown completes.
final class HardwareInput {
    let hid = MK3HIDEngine()
    private var runLoop: CFRunLoop?
    private let stopped = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var generation = 0
    private var pending = 0
    private var controlPage = false

    func start() {
        guard runLoop == nil else { return }
        let ready = DispatchSemaphore(value: 0)
        let thread = Thread {
            let port = Port()
            RunLoop.current.add(port, forMode: .default)
            self.runLoop = CFRunLoopGetCurrent()
            self.hid.start()
            ready.signal()
            CFRunLoopRun()
            self.hid.stop()
            port.invalidate()
            self.stopped.signal()
        }
        thread.name = "MK3 HID input"
        thread.qualityOfService = .userInteractive
        thread.start()
        ready.wait()
    }

    func stop() {
        guard let runLoop else { return }
        CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue) { CFRunLoopStop(runLoop) }
        CFRunLoopWakeUp(runLoop)
        stopped.wait()
        self.runLoop = nil
        lock.withLock { generation += 1; pending = 0 }
    }

    func setControlPage(_ value: Bool) { lock.withLock { controlPage = value } }

    // Button/encoder callbacks may change the routing of subsequent pads. Keep those pads
    // behind pending controls, then return to direct performance delivery once main catches up.
    func deliverControl(affectsPads: Bool = true, _ body: @escaping () -> Void) {
        let received = DispatchTime.now().uptimeNanoseconds
        let epoch = lock.withLock {
            if affectsPads { pending += 1 }
            return generation
        }
        DispatchQueue.main.async {
            guard self.lock.withLock({ self.generation == epoch }) else { return }
            LiveBridge.$hardwareReceivedNS.withValue(received, operation: body)
            if affectsPads { self.lock.withLock { self.pending -= 1 } }
        }
    }

    func deliverPerformance(_ sample: () -> Void) -> Bool {
        lock.withLock {
            guard !controlPage && pending == 0 else { return false }
            sample()
            return true
        }
    }
}
