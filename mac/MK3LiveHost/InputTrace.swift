import Foundation
import os

final class InputTrace {
    static let captureDirectory = URL.applicationSupportDirectory.appendingPathComponent("MK3Live/Captures")
    enum Kind: String {
        case pad, knob, button, encoder, strip, midiSent, frameQueued, frameWritten, padMidiSent, velocityMode
    }

    struct Sample {
        let time: UInt64
        let kind: Kind
        let index, value, span: Int
        var line: String { "\(time)\t\(kind)\t\(index)\t\(value)\t\(span)" }
    }

    private struct State {
        var samples = [Sample]()
        var file: URL?
        var latest: Sample?
        var active = false
        var observeLatest = false
        var full = false
        var dirty = true
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let writer = DispatchQueue(label: "mk3live.capture-writer", qos: .utility)
    let directory: URL
    private let onSave: (Result<URL, Error>) -> Void

    init(directory: URL = InputTrace.captureDirectory,
         onSave: @escaping (Result<URL, Error>) -> Void) {
        self.directory = directory
        self.onSave = onSave
    }

    static func write(_ samples: [Sample], to url: URL) throws {
        let lines = ["uptime_ns\tkind\tindex\tvalue\tspan"] + samples.map(\.line)
        try lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    private func enqueueSave(_ samples: [Sample], to file: URL) {
        writer.async { [directory, onSave] in
            onSave(Result {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try Self.write(samples, to: file)
                return file
            })
        }
    }

    func setObserveLatest(_ observed: Bool) {
        state.withLock {
            $0.observeLatest = observed
            if observed { $0.dirty = true }
        }
    }

    func record(_ kind: Kind, _ index: Int, _ value: Int, _ span: Int = 0, captureOnly: Bool = false) {
        let toSave: ([Sample], URL)? = state.withLock { s in
            guard s.active || (!captureOnly && s.observeLatest) else { return nil }
            let sample = Sample(time: s.active ? DispatchTime.now().uptimeNanoseconds : 0,
                                kind: kind, index: index, value: value, span: span)
            if s.active || s.latest?.kind != kind || s.latest?.index != index || s.latest?.value != value {
                s.dirty = true
                s.latest = sample
            }
            if s.active {
                s.samples.append(sample)
                if s.samples.count == 32768 {
                    s.full = true
                    s.active = false
                    return s.file.map { (s.samples, $0) }
                }
            }
            return nil
        }
        if let toSave { enqueueSave(toSave.0, to: toSave.1) }
    }

    func start(velocity: Int? = nil) {
        let stamp = Date().ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let file = directory.appendingPathComponent("mk3-input-\(stamp)-\(UUID()).tsv")
        state.withLock { s in
            guard !s.active else { return }
            s.file = file
            s.samples.removeAll(keepingCapacity: true)
            if let velocity {
                s.samples.append(Sample(time: DispatchTime.now().uptimeNanoseconds, kind: .velocityMode,
                                        index: 0, value: velocity, span: 0))
            }
            s.full = false
            s.active = true
            s.dirty = true
        }
    }

    func toggle(velocity: Int? = nil) -> Bool {
        if isActive {
            stop()
            return false
        }
        start(velocity: velocity)
        return true
    }

    func stop() {
        let toSave: ([Sample], URL)? = state.withLock { s in
            guard s.active else { return nil }
            s.dirty = true
            s.active = false
            return s.file.map { (s.samples, $0) }
        }
        if let toSave { enqueueSave(toSave.0, to: toSave.1) }
    }

    func finishAndWait() {
        stop()
        writer.sync {}
    }

    func takeStatus() -> (Sample?, Int, Bool)? {
        state.withLock { s in
            guard s.dirty else { return nil }
            s.dirty = false
            return (s.latest, s.samples.count, s.full)
        }
    }

    /// Copy only new rows so the HID writer can keep appending while the inspector checks them.
    func samples(since offset: Int) -> [Sample] {
        state.withLock { Array($0.samples.dropFirst(offset)) }
    }

    var file: URL? { state.withLock { $0.file } }
    var isActive: Bool { state.withLock { $0.active } }
    var counts: (count: Int, full: Bool) { state.withLock { ($0.samples.count, $0.full) } }
    var captured: [Sample] { state.withLock { $0.samples } }
}
