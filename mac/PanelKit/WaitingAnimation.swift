import CoreGraphics
import Foundation
import ImageIO
import MK3Kit

/// The "Waiting for Live" animation. Its frames are decoded off the main thread, pre-scaled to the display
/// once, and released when Live connects (about 20 MB while held).
public final class WaitingAnimation {
    private static let lock = NSLock()
    private static var loaded: WaitingAnimation?
    private static var loading = false
    private static let queue = DispatchQueue(label: "WaitingAnimation.decode", qos: .utility)

    /// The decoded animation, or nil until `preload` finishes. Safe from any thread.
    public static var current: WaitingAnimation? {
        get { lock.lock(); defer { lock.unlock() }; return loaded }
        set { lock.lock(); loaded = newValue; lock.unlock() }
    }

    /// Decodes in the background, then calls `completion` on the main queue. Does nothing while loaded or loading.
    public static func preload(completion: @escaping () -> Void) {
        lock.lock()
        guard loaded == nil, !loading else { lock.unlock(); return }
        loading = true
        lock.unlock()
        queue.async {
            let animation = decode()
            lock.lock()
            loading = false
            if animation != nil { loaded = animation }
            lock.unlock()
            if animation != nil { DispatchQueue.main.async(execute: completion) }
        }
    }

    /// Drops the frames. A face already rendering keeps its own reference until it finishes.
    public static func release() {
        current = nil
    }

    /// Decodes the bundled GIF synchronously into display-sized frames.
    public static func decode() -> WaitingAnimation? {
        guard let url = Bundle.module.url(forResource: "WaitingForLive", withExtension: "gif"),
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let width = CGFloat(MK3DisplayProtocol.width), height = CGFloat(MK3DisplayProtocol.height)
        // One canvas for every frame: each frame is drawn over the full display, so nothing carries over.
        let canvas = MK3DisplayProtocol.makeCanvas(antialias: true)
        canvas.interpolationQuality = .high
        let bg = PanelFace.RGB.bg
        var frames: [CGImage] = []
        var ends: [TimeInterval] = []
        for index in 0..<CGImageSourceGetCount(source) {
            guard let image = CGImageSourceCreateImageAtIndex(source, index, nil), image.width > 0 else { return nil }
            canvas.setFillColor(red: bg.r, green: bg.g, blue: bg.b, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // Aspect-fill across the width, centred vertically, and dimmed so the text over it stays readable.
            let drawHeight = width * CGFloat(image.height) / CGFloat(image.width)
            canvas.saveGState()
            canvas.setAlpha(0.38)
            canvas.draw(image, in: CGRect(x: 0, y: (height - drawHeight) / 2, width: width, height: drawHeight))
            canvas.restoreGState()
            guard let scaled = canvas.makeImage() else { return nil }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
            ends.append((ends.last ?? 0) + frameDelay(properties))
            frames.append(scaled)
        }
        guard let duration = ends.last, duration > 0 else { return nil }
        return WaitingAnimation(frames: frames, ends: ends, duration: duration)
    }

    /// The frame's delay as browsers play it: the unclamped delay, else the clamped one, and 0.1 s when a
    /// GIF asks for (almost) none.
    static func frameDelay(_ properties: [CFString: Any]?) -> TimeInterval {
        let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
        let unclamped = gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0
        let clamped = gif?[kCGImagePropertyGIFDelayTime] as? Double ?? 0
        let delay = unclamped > 0.011 ? unclamped : clamped
        return delay > 0.011 ? delay : 0.1
    }

    public let frames: [CGImage]
    private let ends: [TimeInterval]
    private let duration: TimeInterval

    init(frames: [CGImage], ends: [TimeInterval], duration: TimeInterval) {
        self.frames = frames
        self.ends = ends
        self.duration = duration
    }

    public func sample(at time: TimeInterval) -> (frame: Int, remaining: TimeInterval) {
        let position = time.truncatingRemainder(dividingBy: duration)
        let frame = ends.firstIndex { position < $0 } ?? 0
        return (frame, ends[frame] - position)
    }
}
