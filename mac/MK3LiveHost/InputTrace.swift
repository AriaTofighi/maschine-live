import Foundation
import os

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

    private struct State {
        var samples = [Sample]()
        var latest: Sample?
        var active = false
        var observeLatest = false
        var full = false
        var dirty = true
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let writer = DispatchQueue(label: "mk3live.capture-writer", qos: .utility)
    private let directory: URL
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

    private func enqueueSave(_ samples: [Sample]) {
        writer.async { [directory, onSave] in
            onSave(Result {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let stamp = Date().ISO8601Format().replacingOccurrences(of: ":", with: "-")
                let file = directory.appendingPathComponent("mk3-input-\(stamp)-\(UUID()).tsv")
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
        let toSave: [Sample]? = state.withLock { s in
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
                    return s.samples
                }
            }
            return nil
        }
        if let toSave { enqueueSave(toSave) }
    }

    func toggle() -> Bool {
        let (nowActive, toSave) = state.withLock { s -> (Bool, [Sample]?) in
            var snapshot: [Sample]?
            if s.active {
                s.active = false
                snapshot = s.samples
            } else {
                s.samples.removeAll(keepingCapacity: true)
                s.full = false
                s.active = true
            }
            s.dirty = true
            return (s.active, snapshot)
        }
        if let toSave { enqueueSave(toSave) }
        return nowActive
    }

    func finishAndWait() {
        let toSave: [Sample]? = state.withLock { s in
            guard s.active else { return nil }
            s.active = false
            return s.samples
        }
        if let toSave { enqueueSave(toSave) }
        writer.sync {}
    }

    func takeStatus() -> (Sample?, Int, Bool)? {
        state.withLock { s in
            guard s.dirty else { return nil }
            s.dirty = false
            return (s.latest, s.samples.count, s.full)
        }
    }

    var isActive: Bool { state.withLock { $0.active } }
    var counts: (count: Int, full: Bool) { state.withLock { ($0.samples.count, $0.full) } }
    var captured: [Sample] { state.withLock { $0.samples } }
}
