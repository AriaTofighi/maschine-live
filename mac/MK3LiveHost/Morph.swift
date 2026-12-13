import AppKit
import QuartzCore

/// A cubic Bézier timing curve, evaluated the way Core Animation does.
struct TimingCurve {
    let x1, y1, x2, y2: Double

    /// Quick to start, long soft landing.
    static let glide = TimingCurve(x1: 0.22, y1: 0.9, x2: 0.24, y2: 1)

    func callAsFunction(_ t: Double) -> Double {
        guard t > 0 else { return 0 }
        guard t < 1 else { return 1 }
        func sample(_ a: Double, _ b: Double, _ s: Double) -> Double {
            let u = 1 - s
            return 3 * u * u * s * a + 3 * u * s * s * b + s * s * s
        }
        var lo = 0.0, hi = 1.0, s = t
        for _ in 0..<24 {
            s = (lo + hi) / 2
            if sample(x1, x2, s) < t { lo = s } else { hi = s }
        }
        return sample(y1, y2, s)
    }
}

/// Moves the window, the faceplate zoom and the inspector together, frame by frame,
/// so the controller never shrinks before it grows.
final class Morph: NSObject {
    struct State {
        var frame: NSRect
        var reveal: CGFloat
        var inspector: CGFloat
    }

    private weak var window: NSWindow?
    private let apply: (State) -> Void
    private var link: CADisplayLink?
    private var from: State?, to: State?
    private var start: CFTimeInterval = 0
    private let duration: CFTimeInterval
    private let curve: TimingCurve
    private var finished: (() -> Void)?

    init(window: NSWindow, duration: CFTimeInterval = 0.42, curve: TimingCurve = .glide, apply: @escaping (State) -> Void) {
        self.window = window
        self.duration = duration
        self.curve = curve
        self.apply = apply
    }

    var isRunning: Bool { link != nil }

    func run(from: State, to: State, finished: @escaping () -> Void) {
        link?.invalidate()
        self.from = from
        self.to = to
        self.finished = finished
        start = CACurrentMediaTime()
        guard let view = window?.contentView, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            stop(at: to)
            return
        }
        let link = view.displayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        // An occluded window can stop receiving display ticks mid-transition.
        DispatchQueue.main.asyncAfter(deadline: .now() + duration + 0.1) { [weak self, weak link] in
            guard let self, let link, self.link === link else { return }
            self.stop(at: to)
        }
    }

    /// Applies a state at once, cancelling any animation in flight.
    func jump(to state: State, finished: @escaping () -> Void) {
        self.finished = finished
        stop(at: state)
    }

    @objc private func step(_ link: CADisplayLink) {
        guard let from, let to else { return }
        let t = min(1, (link.targetTimestamp - start) / duration)
        guard t < 1 else { stop(at: to); return }
        let e = CGFloat(curve(t))
        func mix(_ a: CGFloat, _ b: CGFloat) -> CGFloat { a + (b - a) * e }
        // Round the top edge and size, not the origin, so the title bar stays perfectly still.
        let height = mix(from.frame.height, to.frame.height).rounded()
        let top = mix(from.frame.maxY, to.frame.maxY).rounded()
        let frame = NSRect(x: mix(from.frame.minX, to.frame.minX).rounded(), y: top - height,
                           width: mix(from.frame.width, to.frame.width).rounded(), height: height)
        apply(State(frame: frame, reveal: mix(from.reveal, to.reveal), inspector: mix(from.inspector, to.inspector)))
    }

    private func stop(at state: State) {
        link?.invalidate()
        link = nil
        apply(state)
        let done = finished
        finished = nil
        done?()
    }
}
