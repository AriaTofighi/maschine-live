import Foundation

/// For recurring UI work with an explicit lifetime. Owners capture themselves weakly.
final class MainLoopTimer {
    private let interval: TimeInterval
    private let tolerance: TimeInterval?
    private let tick: () -> Void
    private var timer: Timer?

    init(every interval: TimeInterval, tolerance: TimeInterval? = nil, tick: @escaping () -> Void) {
        self.interval = interval
        self.tolerance = tolerance
        self.tick = tick
    }

    var active: Bool {
        get { timer != nil }
        set {
            guard newValue != active else { return }
            guard newValue else {
                timer?.invalidate()
                timer = nil
                return
            }
            let next = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
            if let tolerance { next.tolerance = tolerance }
            RunLoop.main.add(next, forMode: .common)
            timer = next
        }
    }

    deinit { timer?.invalidate() }
}
