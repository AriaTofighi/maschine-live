import Foundation

final class InputTrace {
    enum Kind: Int {
        case pad, knob, button, encoder, strip, midiSent, frameQueued, frameWritten
    }

    struct Sample {
        let time: UInt64
        let kind: Kind
        let index, value, span: Int
        var line: String { "\(time)\t\(kind)\t\(index)\t\(value)\t\(span)" }
    }
    private let lock = NSLock()
    private var samples = [Sample]()
    private var latest: Sample?
    private var active = false
    private var full = false
    private var dirty = true

    func record(_ kind: Kind, _ index: Int, _ value: Int, _ span: Int = 0, captureOnly: Bool = false) {
        lock.withLock {
            guard active || !captureOnly else { return }
            let sample = Sample(time: active ? DispatchTime.now().uptimeNanoseconds : 0,
                                kind: kind, index: index, value: value, span: span)
            if active || latest?.kind != kind || latest?.index != index || latest?.value != value {
                dirty = true
                latest = sample
            }
            if active {
                samples.append(sample)
                if samples.count == 32768 { active = false; full = true }
            }
        }
    }

    func toggle() -> Bool {
        lock.withLock {
            active.toggle()
            if active { samples.removeAll(keepingCapacity: true); full = false }
            dirty = true
            return active
        }
    }
    func takeStatus() -> (Sample?, Int, Bool)? {
        lock.withLock {
            guard dirty else { return nil }
            dirty = false
            return (latest, samples.count, full)
        }
    }
    var counts: (count: Int, full: Bool) { lock.withLock { (samples.count, full) } }
    var captured: [Sample] { lock.withLock { samples } }
}
