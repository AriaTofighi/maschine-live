import Foundation
import CoreGraphics
import IOKit
import IOUSBHost

/// Reasons why opening the display interface or transferring to it failed.
///
/// The `errorDescription` strings are currently in Chinese.
public enum MK3DisplayError: LocalizedError {
    /// The MK3 display interface was not found (device not plugged in, or still enumerating).
    case interfaceNotFound
    /// Another process has exclusive access to the interface (usually the NI background agents
    /// NIHostIntegrationAgent / NIHardwareAgent).
    case exclusivelyOwned(owner: String)
    /// Any other IOUSBHost error.
    case usb(NSError)

    public var errorDescription: String? {
        switch self {
        case .interfaceNotFound: return "找不到 MK3 屏幕接口(设备未插?)"
        case .exclusivelyOwned(let owner): return "被「\(owner)」独占"
        case .usb(let e): return e.localizedDescription
        }
    }
}

/// The MK3 dual-display engine (IOUSBHost, with exclusive access to USB interface 5).
///
/// ```swift
/// let display = MK3DisplayEngine()
/// display.autoRetryInterval = 5          // optional: retry every 5 s while NI background agents hold the interface
/// display.onStatus = { print($0) }
/// display.claim()                          // more reliable when called about 0.8 s after HID connects
/// display.send(display: 0, image: someCGImage)     // left display
/// display.send(display: 1, pixels565: rgb565)      // right display
/// ```
///
/// - `send` can be called at high frequency from any thread: only the **latest frame** per display
///   is kept (any backlog is dropped), and the transfer is skipped when the content matches the
///   previous frame.
/// - USB transfers run on an internal serial queue; `onStatus` is called on the main thread.
/// - ⚠ Exclusive access: with NI software installed, launchd starts **NIHostIntegrationAgent** when
///   the device is plugged in, and it claims the interface. When `claim()` fails, `Status.busy`
///   includes the owner's name; run `pkill -f NIHostIntegrationAgent; pkill -f NIHardwareAgent`
///   and retry (they don't respawn immediately).
public final class MK3DisplayEngine {
    public enum Status: Equatable {
        /// Not claimed, or released.
        case off
        /// The interface is ready for sending.
        case connected
        /// Claiming or transferring failed, with a reason (currently in Chinese); see `lastError`
        /// for details.
        case busy(String)
    }

    /// Delivered on the main queue after a successful USB write.
    public var onFrameWritten: ((Int, UInt64) -> Void)?
    public var onStatus: ((Status) -> Void)?
    public private(set) var status: Status = .off
    /// The reason for the most recent failure (an `MK3DisplayError`), cleared on success.
    public private(set) var lastError: Error?

    /// When non-nil, the engine retries at this interval (in seconds) after `claim()` fails (or a
    /// transfer is interrupted), until it succeeds or `release()` is called.
    public var autoRetryInterval: TimeInterval?

    private let queue = DispatchQueue(label: "mk3kit.display", qos: .userInitiated)
    private var interface: IOUSBHostInterface?
    private var pipe: IOUSBHostPipe?
    private var lastSent: [Int: [UInt8]] = [:]
    private var fullPackets: [Int: NSMutableData] = [:]
    private var regionPackets: [Int: NSMutableData] = [:]
    private var regionWrites = true
    public private(set) var isRegionWritesEnabled = true

    /// Enables pair-aligned partial transfers after checking placement on the attached hardware.
    public func setRegionWrites(_ enabled: Bool) {
        isRegionWritesEnabled = enabled
        queue.async {
            self.regionWrites = enabled
            self.clearCache()
        }
    }
    private var wantsClaim = false
    private var retryScheduled = false

    // Pending frames: only the latest frame per display is kept, protected by pendingLock
    // (send can be called from any thread). If multiple frames coalesce while USB is busy,
    // dirtyRows is merged so no changed scanline is missed.
    private struct PendingFrame {
        var pixels: [UInt8]
        var dirtyRegions: [MK3DisplayProtocol.DirtyRect]?
        var written: ((UInt64) -> Void)?
    }
    private let pendingLock = NSLock()
    private var pending: [Int: PendingFrame] = [:]

    public init() {}

    deinit {
        pipe = nil
        interface?.destroy()
    }

    private func setStatus(_ s: Status) {
        status = s
        DispatchQueue.main.async { self.onStatus?(s) }
    }

    // MARK: Claim / release

    /// Attempts to claim the display interface.
    ///
    /// Asynchronous; the result is reported through `onStatus`. Does nothing if already claimed.
    public func claim() {
        queue.async { [weak self] in
            guard let self else { return }
            self.wantsClaim = true
            self.tryOpen()
        }
    }

    /// Releases the interface and cancels automatic retries.
    ///
    /// The displays keep showing the last image.
    public func release() {
        queue.async { [weak self] in
            guard let self else { return }
            self.wantsClaim = false
            self.tearDown()
            self.setStatus(.off)
        }
    }

    /// Forces the next frame to be sent in full, for example after switching byte order.
    public func invalidateCache() {
        queue.async { [weak self] in
            self?.clearCache()
        }
    }

    // MARK: Sending

    /// Sends one screen of RGB565 pixels.
    ///
    /// `display` is 0 for the left display and 1 for the right; `pixels565` must be exactly
    /// `MK3DisplayProtocol.payloadBytes` bytes. Frames are silently dropped when the interface is
    /// not claimed, skipped when identical to the previous frame, and only the latest frame is
    /// kept under high-frequency calls.
    public func send(display: Int, pixels565: [UInt8], dirtyRows: Range<Int>? = nil) {
        let regions = dirtyRows.map { [MK3DisplayProtocol.DirtyRect(x: 0..<MK3DisplayProtocol.width, y: $0)] }
        send(display: display, pixels565: pixels565, dirtyRegions: regions)
    }

    /// The optional completion follows the newest coalesced frame and runs on main only after a successful write.
    public func send(display: Int, pixels565: [UInt8], dirtyRegions: [MK3DisplayProtocol.DirtyRect]?,
                     written: ((UInt64) -> Void)? = nil) {
        guard display == 0 || display == 1 else {
            assertionFailure("MK3DisplayEngine: display 只能是 0(左)或 1(右)")
            return
        }
        guard pixels565.count == MK3DisplayProtocol.payloadBytes else {
            assertionFailure("MK3DisplayEngine: 像素数据必须为 \(MK3DisplayProtocol.payloadBytes) 字节")
            return
        }
        let needsWorker = pendingLock.withLock { () -> Bool in
            if let existing = pending[display] {
                let merged: [MK3DisplayProtocol.DirtyRect]?
                if let a = existing.dirtyRegions, let b = dirtyRegions {
                    var combined = a
                    for rect in b where !rect.isEmpty && !combined.contains(rect) {
                        combined.append(rect)
                    }
                    if combined.count <= 4 {
                        merged = combined
                    } else if let first = combined.first {
                        let minX = combined.reduce(first.x.lowerBound) { min($0, $1.x.lowerBound) }
                        let maxX = combined.reduce(first.x.upperBound) { max($0, $1.x.upperBound) }
                        let minY = combined.reduce(first.y.lowerBound) { min($0, $1.y.lowerBound) }
                        let maxY = combined.reduce(first.y.upperBound) { max($0, $1.y.upperBound) }
                        merged = [MK3DisplayProtocol.DirtyRect(x: minX..<maxX, y: minY..<maxY)]
                    } else {
                        merged = []
                    }
                } else {
                    merged = nil
                }
                pending[display] = PendingFrame(pixels: pixels565, dirtyRegions: merged, written: written)
                return false
            }
            pending[display] = PendingFrame(pixels: pixels565, dirtyRegions: dirtyRegions, written: written)
            return true
        }
        guard needsWorker else { return }
        queue.async { [weak self] in
            guard let self else { return }
            guard let frame = self.pendingLock.withLock({ self.pending.removeValue(forKey: display) }) else {
                return   // already taken by a newer frame
            }
            self.transmit(display: display, pixels565: frame.pixels, dirtyRegions: frame.dirtyRegions, completion: frame.written)
        }
    }

    /// Run on the main queue after previously submitted writes finish, including identical or skipped frames.
    public func afterPendingTransfers(_ completion: @escaping () -> Void) {
        queue.async { DispatchQueue.main.async(execute: completion) }
    }

    /// Sends a `CGImage`, stretched to 480×272 and converted to RGB565.
    public func send(display: Int, image: CGImage, bigEndian: Bool = true, antialias: Bool = true) {
        send(display: display, pixels565: MK3DisplayProtocol.rgb565(from: image, bigEndian: bigEndian, antialias: antialias))
    }

    /// Draws on a new canvas with a closure and sends the result.
    ///
    /// The closure runs synchronously on the calling thread.
    public func send(display: Int, bigEndian: Bool = true, antialias: Bool = false, draw: (CGContext) -> Void) {
        send(display: display, pixels565: MK3DisplayProtocol.rgb565(bigEndian: bigEndian, antialias: antialias, draw: draw))
    }

    /// Clears both displays to black.
    public func clear() {
        let black = [UInt8](repeating: 0, count: MK3DisplayProtocol.payloadBytes)
        send(display: 0, pixels565: black)
        send(display: 1, pixels565: black)
    }

    // MARK: Diagnostics

    /// Detects common NI background processes, the most common cause of display interface
    /// conflicts.
    ///
    /// - Returns: A comma-separated list of process names, or `nil` if none are running.
    public static func currentExclusiveOwner() -> String? {
        let s = findDisplayInterface()
        guard s != 0 else { return nil }
        defer { IOObjectRelease(s) }
        return exclusiveOwner(of: s)
    }

    // MARK: Internals (all run on `queue`)

    private func tryOpen() {
        guard interface == nil else { return }
        do {
            try openInterface()
            clearCache()
            lastError = nil
            setStatus(.connected)
        } catch {
            lastError = error
            MK3Log.info("屏幕接口占用失败: \(error.localizedDescription)")
            setStatus(.busy(error.localizedDescription))
            scheduleRetry()
        }
    }

    private func scheduleRetry() {
        guard let interval = autoRetryInterval, wantsClaim, !retryScheduled else { return }
        retryScheduled = true
        queue.asyncAfter(deadline: .now() + interval) { [weak self] in
            guard let self else { return }
            self.retryScheduled = false
            guard self.wantsClaim, self.interface == nil else { return }
            self.tryOpen()
        }
    }

    private func tearDown() {
        pipe = nil
        interface?.destroy()
        interface = nil
        clearCache()
        pendingLock.withLock { pending.removeAll() }
    }

    private func clearCache() {
        lastSent.removeAll()
        fullPackets.removeAll()
        regionPackets.removeAll()
    }

    private func scratchRegionPacket(display: Int) -> NSMutableData {
        if let existing = regionPackets[display] { return existing }
        let fresh = NSMutableData(capacity: 28 + MK3DisplayProtocol.payloadBytes) ?? NSMutableData()
        regionPackets[display] = fresh
        return fresh
    }

    private func updateLastSent(display: Int, pixels: [UInt8], region: (x: Range<Int>, y: Range<Int>)?) {
        guard lastSent[display] != nil, let region else {
            // Allocate an owned copy so we do not retain the caller's array buffer (preventing COW).
            var owned = [UInt8](repeating: 0, count: MK3DisplayProtocol.payloadBytes)
            pixels.withUnsafeBytes { src in
                owned.withUnsafeMutableBytes { dst in
                    _ = memcpy(dst.baseAddress!, src.baseAddress!, src.count)
                }
            }
            lastSent[display] = owned
            return
        }
        let width = MK3DisplayProtocol.width
        pixels.withUnsafeBytes { src in
            lastSent[display]?.withUnsafeMutableBytes { dst in
                let srcPtr = src.baseAddress!
                let dstPtr = dst.baseAddress!
                if region.x.count == width {
                    let offset = region.y.lowerBound * width * 2
                    memcpy(dstPtr + offset, srcPtr + offset, region.y.count * width * 2)
                } else {
                    let rowBytes = region.x.count * 2
                    for row in region.y {
                        let offset = (row * width + region.x.lowerBound) * 2
                        memcpy(dstPtr + offset, srcPtr + offset, rowBytes)
                    }
                }
            }
        }
    }

    private func fullPacket(display: Int, pixels: [UInt8]) -> NSMutableData? {
        if let cached = fullPackets[display] {
            let payload = cached.mutableBytes + 20
            return pixels.withUnsafeBytes { new in
                guard memcmp(payload, new.baseAddress!, new.count) != 0 else { return nil }
                memcpy(payload, new.baseAddress!, new.count)
                return cached
            }
        }
        let packet = NSMutableData(data: MK3DisplayProtocol.fullFrameTransfer(display: display, pixels565: pixels))
        fullPackets[display] = packet
        return packet
    }

    private func transmit(display: Int, pixels565: [UInt8], dirtyRegions: [MK3DisplayProtocol.DirtyRect]?, completion: ((UInt64) -> Void)?) {
        guard let pipe else { return }
        do {
            if !regionWrites {
                guard let full = fullPacket(display: display, pixels: pixels565) else { return }
                var written = 0
                try pipe.__sendIORequest(with: full, bytesTransferred: &written, completionTimeout: 3.0)
                guard written == full.length else { throw CocoaError(.fileWriteUnknown) }
            } else if let previous = lastSent[display] {
                let regionsToSend: [(x: Range<Int>, y: Range<Int>)]
                if let dirtyRegions, !dirtyRegions.isEmpty {
                    let tightened = dirtyRegions.compactMap { rect in
                        MK3DisplayProtocol.changedRegion(previous: previous, pixels: pixels565, x: rect.x, rows: rect.y)
                    }
                    guard !tightened.isEmpty else { return }
                    if tightened.count > 1 {
                        let minX = tightened.map(\.x.lowerBound).min()!
                        let maxX = tightened.map(\.x.upperBound).max()!
                        let minY = tightened.map(\.y.lowerBound).min()!
                        let maxY = tightened.map(\.y.upperBound).max()!
                        let unionPixels = (maxX - minX) * (maxY - minY)
                        let splitPixels = tightened.reduce(0) { $0 + $1.x.count * $1.y.count }
                        // Merge nearby strips (such as consecutive playhead steps) into one atomic blit.
                        regionsToSend = (unionPixels - splitPixels > 4096 && splitPixels * 2 < unionPixels)
                            ? tightened : [(minX..<maxX, minY..<maxY)]
                    } else {
                        regionsToSend = tightened
                    }
                } else {
                    guard let region = MK3DisplayProtocol.changedRegion(previous: previous, pixels: pixels565) else { return }
                    regionsToSend = [region]
                }
                let scratch = scratchRegionPacket(display: display)
                for region in regionsToSend {
                    MK3DisplayProtocol.writeTransfer(display: display, pixels565: pixels565, x: region.x, y: region.y, into: scratch)
                    var written = 0
                    try pipe.__sendIORequest(with: scratch, bytesTransferred: &written, completionTimeout: 3.0)
                    guard written == scratch.length else { throw CocoaError(.fileWriteUnknown) }
                    updateLastSent(display: display, pixels: pixels565, region: region)
                }
            } else {
                let scratch = scratchRegionPacket(display: display)
                MK3DisplayProtocol.writeTransfer(display: display, pixels565: pixels565,
                                                 x: 0..<MK3DisplayProtocol.width, y: 0..<MK3DisplayProtocol.height, into: scratch)
                var written = 0
                try pipe.__sendIORequest(with: scratch, bytesTransferred: &written, completionTimeout: 3.0)
                guard written == scratch.length else { throw CocoaError(.fileWriteUnknown) }
                updateLastSent(display: display, pixels: pixels565, region: nil)
            }
            let completed = DispatchTime.now().uptimeNanoseconds
            DispatchQueue.main.async {
                completion?(completed)
                self.onFrameWritten?(display, completed)
            }
        } catch {
            // Transfer failed (cable unplugged / interface taken) → release and report; if
            // automatic retry is enabled, claim again later.
            let ns = error as NSError
            MK3Log.info("屏幕传输失败 domain=\(ns.domain) code=\(ns.code) \(ns.localizedDescription)")
            lastError = MK3DisplayError.usb(ns)
            tearDown()
            setStatus(.busy("屏幕传输失败:\(ns.localizedDescription)"))
            scheduleRetry()
        }
    }

    /// Finds the MK3 display interface by manual enumeration.
    ///
    /// Note: `IOUSBHostInterface.__createMatchingDictionary` does not match this interface on
    /// macOS 26; manual enumeration plus property filtering is verified on real hardware to be
    /// reliable. The caller must `IOObjectRelease` the returned service.
    private static func findDisplayInterface() -> io_service_t {
        let matching = IOServiceMatching("IOUSBHostInterface")
        var iter: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iter) == KERN_SUCCESS else { return 0 }
        defer { IOObjectRelease(iter) }
        while true {
            let s = IOIteratorNext(iter)
            if s == 0 { return 0 }
            var dict: Unmanaged<CFMutableDictionary>?
            IORegistryEntryCreateCFProperties(s, &dict, kCFAllocatorDefault, 0)
            let p = (dict?.takeRetainedValue() as? [String: Any]) ?? [:]
            if (p["idVendor"] as? Int) == MK3.vendorID,
               (p["idProduct"] as? Int) == MK3.productID,
               (p["bInterfaceNumber"] as? Int) == MK3.displayInterfaceNumber {
                return s
            }
            IOObjectRelease(s)
        }
    }

    private static func exclusiveOwner(of service: io_service_t) -> String? {
        var dict: Unmanaged<CFMutableDictionary>?
        IORegistryEntryCreateCFProperties(service, &dict, kCFAllocatorDefault, 0)
        let p = (dict?.takeRetainedValue() as? [String: Any]) ?? [:]
        return p["UsbExclusiveOwner"] as? String
    }

    private func openInterface() throws {
        let service = Self.findDisplayInterface()
        guard service != 0 else { throw MK3DisplayError.interfaceNotFound }
        defer { IOObjectRelease(service) }
        let owner = Self.exclusiveOwner(of: service)
        do {
            // The IO queue must differ from the queue that sends synchronous requests; otherwise the
            // synchronous wait never receives its completion callback and deadlocks. Pass nil so the
            // framework creates its own.
            let iface = try IOUSBHostInterface(__ioService: service, options: [], queue: nil, interestHandler: nil)
            do {
                let output = try iface.copyPipe(withAddress: MK3.displayEndpointAddress)
                interface = iface
                pipe = output
            } catch {
                iface.destroy()
                throw error
            }
            MK3Log.info("屏幕接口已占用,端点就绪")
        } catch {
            if let owner {
                throw MK3DisplayError.exclusivelyOwned(owner: owner.replacingOccurrences(of: "pid ", with: ""))
            }
            throw MK3DisplayError.usb(error as NSError)
        }
    }
}
