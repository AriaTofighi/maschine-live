import Foundation
import IOKit.hid

/// A direct HID engine for the MK3: it matches the device automatically (with hot-plug support),
/// parses input, and writes LEDs.
///
/// ```swift
/// let hid = MK3HIDEngine()
/// hid.onConnected = { print($0 ? "Connected" : "Disconnected") }
/// hid.onEvent = { event in print(event) }
/// hid.start()
///
/// var frame = MK3LEDFrame()
/// frame.setPad(0, color: .magenta, brightness: .bright)
/// hid.push(frame: frame)
/// ```
///
/// Threading model:
/// - The IOHIDManager is scheduled on the run loop of the thread calling `start()`. Callbacks run there.
/// - Call `start()`, `stop()`, and `setKnobValue` on the same owning thread.
/// - `push(frame:)` can be called from any thread. It writes synchronously under an internal lock;
///   a frame is about 100 bytes and takes on the order of milliseconds.
/// - Keep the engine alive until the app exits, and release it on the same owning thread.
///
/// Only one MK3 is supported; a second device is ignored.
/// ⚠ Requires the Input Monitoring permission; see `MK3InputMonitoringAccess`.
public final class MK3HIDEngine {
    /// Optional, opt-in raw samples for calibration on the HID run loop.
    public var onPadSample: ((Int, Int) -> Void)? {
        didSet { parser.onPadSample = onPadSample }
    }
    /// Optional raw pad samples including the hardware event-type flag nibble `(pad, pressure, flags)`.
    public var onPadRawSample: ((Int, Int, Int) -> Void)? {
        didSet { parser.onPadRawSample = onPadRawSample }
    }
    public var onKnobDelta: ((Int, Int, Int) -> Void)?
    public var onEvent: ((MK3Event) -> Void)?
    public var onConnected: ((Bool) -> Void)?

    public private(set) var isConnected = false
    /// The number of LED frames pushed so far (diagnostics).
    public var pushCount: Int { lock.withLock { _pushCount } }
    /// The `IOReturn` results of the two reports in the most recent push (diagnostics).
    public var lastPushResults: (report80: IOReturn, report81: IOReturn) { lock.withLock { _lastPushResults } }

    private var inputRunLoop: CFRunLoop = CFRunLoopGetMain()
    private var manager: IOHIDManager?
    private var parser = MK3InputParser()
    private var events = [MK3Event]()
    private var knobTurns: [(Int, Int, Int)] = []
    // IOKit keeps writing into this buffer, so it must outlive the whole registration
    // (allocated once for the engine's lifetime).
    private let reportBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 256)
    private var loggedReportIDs = Set<UInt8>()
    private var started = false

    // The state below is shared across threads (device lifecycle on the input thread vs. push from
    // any thread) and is protected by `lock`.
    private let lock = NSLock()
    private var device: IOHIDDevice?
    private var lastButtons: [UInt8]?
    private var lastPads: [UInt8]?
    private var _pushCount = 0
    private var _lastPushResults: (report80: IOReturn, report81: IOReturn) = (0, 0)
    private var ledLogState = 0   // 0 = not logged yet / 1 = success logged / 2 = failure logged

    public init() {
        // 80 button bits, up to 8 encoder steps, 11 knobs and the strip in one report.
        events.reserveCapacity(100)
        knobTurns.reserveCapacity(11)
    }

    deinit {
        // Unregister callbacks before closing: the callback context is passUnretained(self).
        if let d = lock.withLock({ device }) {
            IOHIDDeviceRegisterInputReportCallback(d, reportBuffer, 256, nil, nil)
            IOHIDDeviceClose(d, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        if let m = manager {
            IOHIDManagerRegisterDeviceMatchingCallback(m, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(m, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(m, inputRunLoop, CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        reportBuffer.deallocate()
    }

    /// Starts watching for the device. Safe to call more than once.
    ///
    /// On start it checks the Input Monitoring permission and requests it if not yet granted.
    /// If the device is already plugged in, `onConnected(true)` is delivered right away.
    public func start() {
        guard !started else { return }
        started = true
        inputRunLoop = CFRunLoopGetCurrent()

        let access = MK3InputMonitoringAccess.current
        MK3Log.info("输入监控权限 = \(access)")
        if access != .granted {
            MK3InputMonitoringAccess.request()
        }

        let m = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        manager = m
        let match: [String: Any] = [
            kIOHIDVendorIDKey: MK3.vendorID,
            kIOHIDProductIDKey: MK3.productID,
        ]
        IOHIDManagerSetDeviceMatching(m, match as CFDictionary)

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(m, { ctx, _, _, device in
            guard let ctx else { return }
            Unmanaged<MK3HIDEngine>.fromOpaque(ctx).takeUnretainedValue().deviceAttached(device)
        }, ctx)
        IOHIDManagerRegisterDeviceRemovalCallback(m, { ctx, _, _, device in
            guard let ctx else { return }
            Unmanaged<MK3HIDEngine>.fromOpaque(ctx).takeUnretainedValue().deviceRemoved(device)
        }, ctx)

        IOHIDManagerScheduleWithRunLoop(m, inputRunLoop, CFRunLoopMode.commonModes.rawValue)
        let r = IOHIDManagerOpen(m, IOOptionBits(kIOHIDOptionsTypeNone))
        if r != kIOReturnSuccess {
            MK3Log.info(String(format: "IOHIDManagerOpen 失败 0x%08x(设备匹配仍会继续尝试)", r))
        }
    }

    /// Stops watching and releases the device.
    ///
    /// The LEDs keep their last state; to turn them off, call `push(frame: .off)` first.
    public func stop() {
        guard started else { return }
        started = false
        let d = lock.withLock { () -> IOHIDDevice? in
            let d = device
            device = nil
            lastButtons = nil
            lastPads = nil
            return d
        }
        if let d {
            IOHIDDeviceRegisterInputReportCallback(d, reportBuffer, 256, nil, nil)
            IOHIDDeviceClose(d, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        if let m = manager {
            IOHIDManagerRegisterDeviceMatchingCallback(m, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(m, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(m, inputRunLoop, CFRunLoopMode.commonModes.rawValue)
            IOHIDManagerClose(m, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        manager = nil
        if isConnected {
            isConnected = false
            onConnected?(false)
        }
    }

    // MARK: Virtual knob values

    /// The current virtual absolute values of all 11 knobs.
    ///
    /// Indices 0-7 are the eight knobs below the displays; 8-10 are the three small top knobs.
    /// Read on the same owning thread.
    public var knobValues: [Int] { parser.knobValues }

    /// Sets the virtual absolute value of knob `i` to `value` (0-127); subsequent turns accumulate
    /// from there. Call on the same owning thread.
    ///
    /// Typical use: before a knob takes over the system volume, set it to the current volume so the
    /// value doesn't jump the moment the knob is touched.
    public func setKnobValue(_ i: Int, _ value: Int) {
        parser.setKnobValue(i, value)
    }

    // MARK: Device lifecycle

    private func deviceAttached(_ d: IOHIDDevice) {
        guard lock.withLock({ device == nil }) else { return }
        let status = IOHIDDeviceOpen(d, IOOptionBits(kIOHIDOptionsTypeNone))
        guard status == kIOReturnSuccess else {
            MK3Log.info(String(format: "HID 打开失败 0x%08x", status))
            return
        }
        parser = MK3InputParser()
        // An idle MK3 may send no interrupt report until the first press. Read the
        // current state before installing callbacks so that press is a change.
        var report = [UInt8](repeating: 0, count: MK3InputParser.bareLength01 + 1)
        report[0] = 0x01
        var length = report.count
        let result = IOHIDDeviceGetReport(d, kIOHIDReportTypeInput, 0x01, &report, &length)
        if result != kIOReturnSuccess || !(0...report.count).contains(length)
            || !parser.seedConnectionReport(Array(report.prefix(length))) {
            MK3Log.info(String(format: "MK3 input snapshot unavailable (0x%08x, %d bytes), waiting for first report",
                               UInt32(bitPattern: result), length))
        }
        parser.onPadSample = onPadSample
        parser.onPadRawSample = onPadRawSample
        parser.onKnobDelta = { [weak self] index, delta, span in
            self?.knobTurns.append((index, delta, span))
        }
        lock.withLock {
            device = d
            lastButtons = nil
            lastPads = nil
        }

        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(d, reportBuffer, 256, { ctx, result, _, type, reportID, report, length in
            guard let ctx, result == kIOReturnSuccess, type == kIOHIDReportTypeInput,
                  (1...256).contains(length), reportID == 1 || reportID == 2 else { return }
            let engine = Unmanaged<MK3HIDEngine>.fromOpaque(ctx).takeUnretainedValue()
            let bytes = UnsafeBufferPointer(start: UnsafePointer(report), count: length)
            engine.handleReport(id: UInt8(reportID), bytes: bytes)
        }, ctx)

        isConnected = true
        onConnected?(true)
    }

    private func deviceRemoved(_ d: IOHIDDevice) {
        let removed = lock.withLock { () -> Bool in
            guard d === device else { return false }
            device = nil
            lastButtons = nil
            lastPads = nil
            return true
        }
        guard removed else { return }
        isConnected = false
        IOHIDDeviceRegisterInputReportCallback(d, reportBuffer, 256, nil, nil)
        IOHIDDeviceClose(d, IOOptionBits(kIOHIDOptionsTypeNone))
        onConnected?(false)
    }

    private func handleReport(id: UInt8, bytes: UnsafeBufferPointer<UInt8>) {
        if !loggedReportIDs.contains(id) {
            loggedReportIDs.insert(id)
            let head = bytes.prefix(8).map { String(format: "%02X", $0) }.joined(separator: " ")
            MK3Log.info("HID report 0x\(String(format: "%02X", id)) 长度 \(bytes.count) 首帧 [\(head)]")
        }
        events.removeAll(keepingCapacity: true)
        parser.parse(reportID: id, bytes: bytes, into: &events)
        // Bind a new touch or mode before its
        // first turn and keep the original gesture alive through its final turn.
        func isTouchRelease(_ event: MK3Event) -> Bool {
            if case .button(let button, false) = event { return button.knobTouchIndex != nil }
            return false
        }
        if MK3Log.verbose {
            for event in events { MK3Log.debug("HID event: \(event)") }
        }
        for event in events where !isTouchRelease(event) { onEvent?(event) }
        for (index, delta, span) in knobTurns { onKnobDelta?(index, delta, span) }
        knobTurns.removeAll(keepingCapacity: true)
        for event in events where isTouchRelease(event) { onEvent?(event) }
    }

    // MARK: LED output

    /// Writes a whole-device LED frame, skipping it if it equals the previous frame.
    ///
    /// Silently ignored when no device is connected. Thread-safe.
    ///
    /// The buffer layout matches hidapi's `mac/hid.c set_report` exactly: for numbered reports the
    /// **first byte of the buffer is the report ID** (0x80 → 63 bytes, 0x81 → 42 bytes), and the
    /// report ID is also passed as the argument. A bare payload has no effect on macOS 26.
    public func push(frame: MK3LEDFrame) {
        lock.lock()
        defer { lock.unlock() }
        guard let d = device else { return }
        let buttonsChanged = frame.report80 != lastButtons
        let padsChanged = frame.report81 != lastPads
        guard buttonsChanged || padsChanged else { return }
        _pushCount += 1
        func write(_ report: [UInt8]) -> IOReturn {
            report.withUnsafeBufferPointer {
                IOHIDDeviceSetReport(d, kIOHIDReportTypeOutput, CFIndex(report[0]), $0.baseAddress!, $0.count)
            }
        }
        let r1 = buttonsChanged ? write(frame.report80) : kIOReturnSuccess
        let r2 = padsChanged ? write(frame.report81) : kIOReturnSuccess
        lastButtons = r1 == kIOReturnSuccess ? frame.report80 : nil
        lastPads = r2 == kIOReturnSuccess ? frame.report81 : nil
        _lastPushResults = (r1, r2)
        if r1 != kIOReturnSuccess || r2 != kIOReturnSuccess {
            if ledLogState != 2 {
                ledLogState = 2
                MK3Log.info(String(format: "LED 写入失败 0x80→0x%08x 0x81→0x%08x",
                                   UInt32(bitPattern: r1), UInt32(bitPattern: r2)))
            }
        } else if ledLogState == 0 {
            ledLogState = 1
            MK3Log.info("LED 首帧写入成功")
        }
    }

    /// Forces the next frame to be sent, for example when the device state may be out of sync with
    /// the cache.
    public func invalidateLEDCache() {
        lock.withLock {
            lastButtons = nil
            lastPads = nil
        }
    }
}
