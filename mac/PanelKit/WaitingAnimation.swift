import CoreGraphics
import Foundation
import ImageIO
import MK3Kit

/// The "Waiting for Live" background. Its frames are decoded off the main thread, pre-scaled to the display
/// once, and released when Live connects (about 20 MB while held for the bundled GIF).
public final class WaitingAnimation {
    /// What plays behind "Waiting for Live": nothing, the bundled GIF, or an image or GIF the user chose.
    public enum Background: Equatable {
        case none
        case animation
        case file(URL)
    }

    private static let lock = NSLock()
    private static var loaded: WaitingAnimation?
    private static var loading = false
    private static var chosen: Background = .animation
    /// Bumped on every change of background, so a decode that started before it is thrown away.
    private static var generation = 0
    /// Long animations keep at most this many frames (each is a display-sized bitmap).
    static let maxFrames = 300

    /// The background to play. Setting it drops the decoded frames; the next `preload` decodes the new one.
    public static var background: Background {
        get { lock.lock(); defer { lock.unlock() }; return chosen }
        set {
            lock.lock()
            chosen = newValue
            loaded = nil
            generation += 1
            lock.unlock()
        }
    }
    private static let queue = DispatchQueue(label: "WaitingAnimation.decode", qos: .utility)

    /// The decoded animation, or nil until `preload` finishes. Safe from any thread.
    public static var current: WaitingAnimation? {
        get { lock.lock(); defer { lock.unlock() }; return loaded }
        set { lock.lock(); loaded = newValue; lock.unlock() }
    }

    /// Decodes in the background, then calls `completion` on the main queue. Does nothing while loaded or loading.
    public static func preload(completion: @escaping () -> Void) {
        lock.lock()
        guard loaded == nil, !loading, chosen != .none else { lock.unlock(); return }
        loading = true
        let wanted = chosen, started = generation
        lock.unlock()
        queue.async {
            let animation = decode(wanted)
            lock.lock()
            loading = false
            let current = started == generation
            if animation != nil, current { loaded = animation }
            lock.unlock()
            // A background picked meanwhile gets its own decode.
            if !current { DispatchQueue.main.async { preload(completion: completion) }; return }
            if animation != nil { DispatchQueue.main.async(execute: completion) }
        }
    }

    /// Drops the frames. A face already rendering keeps its own reference until it finishes.
    public static func release() {
        current = nil
    }

    /// Decodes a background synchronously into display-sized frames: nil for `.none` or an unreadable file.
    public static func decode(_ background: Background = .animation) -> WaitingAnimation? {
        let url: URL?
        switch background {
        case .none: return nil
        case .animation: url = Bundle.module.url(forResource: "WaitingForLive", withExtension: "gif")
        case let .file(file): url = file
        }
        guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let width = CGFloat(MK3DisplayProtocol.width), height = CGFloat(MK3DisplayProtocol.height)
        // One canvas for every frame: each frame is drawn over the full display, so nothing carries over.
        let canvas = MK3DisplayProtocol.makeCanvas(antialias: true)
        canvas.interpolationQuality = .high
        let bg = PanelFace.RGB.bg
        var frames: [CGImage] = []
        var ends: [TimeInterval] = []
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        // A very long GIF keeps every n-th frame, each held for the frames it stands in for.
        let step = max(1, Int((Double(count) / Double(maxFrames)).rounded(.up)))
        for index in stride(from: 0, to: count, by: step) {
            guard let image = CGImageSourceCreateImageAtIndex(source, index, nil), image.width > 0, image.height > 0
            else { return nil }
            canvas.setFillColor(red: bg.r, green: bg.g, blue: bg.b, alpha: 1)
            canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
            // Aspect-fill across the width, centred vertically, and dimmed so the text over it stays readable.
            let drawHeight = width * CGFloat(image.height) / CGFloat(image.width)
            canvas.saveGState()
            canvas.setAlpha(0.38)
            canvas.draw(image, in: CGRect(x: 0, y: (height - drawHeight) / 2, width: width, height: drawHeight))
            canvas.restoreGState()
            guard let scaled = canvas.makeImage() else { return nil }
            var delay: TimeInterval = 0
            for held in index..<min(count, index + step) {
                delay += frameDelay(CGImageSourceCopyPropertiesAtIndex(source, held, nil) as? [CFString: Any])
            }
            ends.append((ends.last ?? 0) + delay)
            frames.append(scaled)
        }
        // A still image needs no ticks: hold its one frame for an hour at a time.
        if frames.count == 1 { ends = [3600] }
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
