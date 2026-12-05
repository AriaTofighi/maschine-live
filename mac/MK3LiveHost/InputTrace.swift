import Foundation

final class InputTrace {
    static let captureDirectory = URL.applicationSupportDirectory.appendingPathComponent("MK3Live/Captures")
    enum Kind: Int {
        case pad, knob, button, encoder, strip, midiSent, frameQueued, frameWritten, padMidiSent
    }

    struct Sample {
        let time: UInt64
        let kind: Kind
        let index, value, span: Int
        var line: String { "\(time)\t\(kind)\t\(index)\t\(value)\t\(span)" }
    }
    private let lock = NSLock()
    private let writer = DispatchQueue(label: "mk3live.capture-writer", qos: .utility)
    private let directory: URL
    private let onSave: (Result<URL, Error>) -> Void
    private var samples = [Sample]()
    private var latest: Sample?
    private var active = false
    private var full = false
    private var dirty = true

    init(directory: URL = InputTrace.captureDirectory,
         onSave: @escaping (Result<URL, Error>) -> Void) {
        self.directory = directory
        self.onSave = onSave
    }

    static func write(_ samples: [Sample], to url: URL) throws {
        let lines = ["uptime_ns\tkind\tindex\tvalue\tspan"] + samples.map(\.line)
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    // Called under the input lock. Only the snapshot goes onto the writer queue.
    private func finishLocked() {
        active = false
        writer.async { [samples, directory, onSave] in
            onSave(Result {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let stamp = Date().ISO8601Format().replacingOccurrences(of: ":", with: "-")
                let file = directory.appendingPathComponent("mk3-input-\(stamp)-\(UUID()).tsv")
                try Self.write(samples, to: file)
                return file
            })
        }
    }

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
                if samples.count == 32768 { full = true; finishLocked() }
            }
        }
    }

    func toggle() -> Bool {
        lock.withLock {
            if active {
                finishLocked()
            } else {
                samples.removeAll(keepingCapacity: true)
                full = false
                active = true
            }
            dirty = true
            return active
        }
    }
    func finishAndWait() {
        lock.withLock { if active { finishLocked() } }
        writer.sync {}
    }
    func takeStatus() -> (Sample?, Int, Bool)? {
        lock.withLock {
            guard dirty else { return nil }
            dirty = false
            return (latest, samples.count, full)
        }
    }
    var isActive: Bool { lock.withLock { active } }
    var counts: (count: Int, full: Bool) { lock.withLock { (samples.count, full) } }
    var captured: [Sample] { lock.withLock { samples } }
}
