import Foundation
import MK3Kit
import PadKit

/// Keys use HID indices, including for pads. The diagram translates them to printed labels.
enum HardwareControl: Hashable {
    case pad(Int), button(MK3Button), knob(Int), encoder, strip

    var key: String {
        switch self {
        case .pad(let i): return "pad.\(i)"
        case .button(let b): return "button.\(b.identifier)"
        case .knob(let i): return "knob.\(i)"
        case .encoder: return "encoder"
        case .strip: return "strip"
        }
    }

    func gesture(named name: String) -> String {
        switch self {
        case .knob, .encoder: return "Turn \(name) both ways on the MK3."
        case .strip: return "Slide along the MK3 strip, then lift your finger."
        case .button(let b) where b.knobTouchIndex != nil || b == .navTouch: return "Touch the physical knob, then lift your finger."
        case .button, .pad: return "Press and release \(name) on the MK3."
        }
    }
}

struct InputProof: Equatable {
    var seen = false
    var complete = false
    var note: Int?
    var inputFile: URL?
    var midiFile: URL?
    var attributed = false
}

/// One capture’s gesture and MIDI evidence, shared by the checklist and TSV reader.
struct CaptureEvidence {
    private(set) var evidence = [HardwareControl: InputProof]()
    private var down = Set<HardwareControl>(), positive = Set<HardwareControl>(), negative = Set<HardwareControl>()
    private var stripStart: Int?, stripMoved = false
    private var previousEdge: (pad: Int, down: Bool, time: UInt64)?
    private var matchedOn = Set<Int>(), taggedOn = [Int: Int]()
    private let bank = PadBank()

    mutating func record(_ kind: InputTrace.Kind?, index i: Int, value v: Int, span: Int, time t: UInt64) {
        let preceding = previousEdge
        previousEdge = nil
        let control: HardwareControl
        switch kind {
        case .pad where (0..<16).contains(i) && (0...4095).contains(v): control = .pad(i)
        case .button where v == 0 || v == 1:
            guard let button = MK3Button(rawValue: i) else { return }
            control = .button(button)
        case .knob where (0..<8).contains(i) && v != 0: control = .knob(i)
        case .encoder where i == 0 && v != 0: control = .encoder
        case .strip where i == 0 && (-1...16383).contains(v): control = .strip
        case .padMidiSent where (0..<16).contains(i) && (0...127).contains(v):
            if span == 144 { taggedOn[i] = v }
            if span == 128, taggedOn.removeValue(forKey: i) == v {
                evidence[.pad(i), default: InputProof()].note = v
                evidence[.pad(i)]?.attributed = true
            }
            return
        case .midiSent:
            // Old captures contain only pitch. Match both adjacent default-map edges of one strike.
            guard let e = preceding, t - e.time <= 10_000_000,
                  i == Int(PadBank.note(e.pad)) else { return }
            if e.down && span == 144 && v > 0 { matchedOn.insert(e.pad) }
            if !e.down && span == 128 && matchedOn.remove(e.pad) != nil && evidence[.pad(e.pad)]?.attributed != true {
                evidence[.pad(e.pad), default: InputProof()].note = i
            }
            return
        default: return
        }
        switch control {
        case .pad, .button:
            let isPad = control == .pad(i)
            let press = isPad ? v >= bank.press : v == 1
            let release = isPad ? v <= bank.release : v == 0
            if press, down.insert(control).inserted, isPad {
                matchedOn.remove(i)
                previousEdge = (i, true, t)
            }
            if release, down.remove(control) != nil {
                evidence[control, default: InputProof()].complete = true
                if isPad { previousEdge = (i, false, t) }
            }
            if isPad && v == 0 && evidence[control] == nil { return }
        case .knob, .encoder:
            if v > 0 { positive.insert(control) } else { negative.insert(control) }
            if positive.contains(control) && negative.contains(control) {
                evidence[control, default: InputProof()].complete = true
            }
        case .strip:
            if v == -1 {
                if stripMoved { evidence[control, default: InputProof()].complete = true }
                stripStart = nil
                stripMoved = false
            } else if let stripStart { stripMoved = stripMoved || stripStart != v }
            else { stripStart = v }
        }
        evidence[control, default: InputProof()].seen = true
    }
}

struct CaptureVerification {
    var controls = [HardwareControl: InputProof]()

    @discardableResult
    mutating func include(_ data: String, file: URL) throws -> [HardwareControl: InputProof] {
        var lines = data.split(whereSeparator: \.isNewline).makeIterator()
        guard lines.next() == "uptime_ns\tkind\tindex\tvalue\tspan" else { throw CocoaError(.fileReadCorruptFile) }
        var capture = CaptureEvidence()
        var previousTime: UInt64 = 0
        while let line = lines.next() {
            let cells = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cells.count == 5, let t = UInt64(cells[0]), t >= previousTime,
                  let i = Int(cells[2]), let v = Int(cells[3]), let span = Int(cells[4]) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            previousTime = t
            capture.record(InputTrace.Kind(rawValue: String(cells[1])), index: i, value: v, span: span, time: t)
        }
        let evidence = capture.evidence
        for (control, result) in evidence {
            var proof = controls[control] ?? InputProof()
            if result.complete || (result.seen && !proof.complete) {
                proof.seen = true
                proof.complete = result.complete
                proof.inputFile = file
            }
            if let note = result.note, result.attributed || !proof.attributed {
                proof.note = note
                proof.attributed = result.attributed
                proof.midiFile = file
            }
            controls[control] = proof
        }
        return evidence
    }
}

struct LiveCheck: Codable, Equatable {
    let control, page, action: String
    let observed: Bool
    let date: Date

    static func acknowledged(_ trace: [String: Any]) -> (control: String, page: String, action: String)? {
        guard trace["ok"] as? Bool == true, let origin = trace["hardware"] as? [String: String],
              let key = origin["control"], let page = origin["page"], let action = trace["action"] as? String else { return nil }
        // Releasing a bank or switching pages can end another control’s gesture.
        guard !["gesture.end", "gesture.held", "page.held", "page.release", "page.padUp"].contains(action) else { return nil }
        return (key, page, (trace["mode"] as? String).map { action + " → " + $0 } ?? action)
    }
}

/// A serial writer owns the log. The inspector only sees published, durable snapshots.
final class LiveVerificationLog {
    private let writer = DispatchQueue(label: "mk3live.verification-writer", qos: .utility)
    private let file: URL
    private var saved = [LiveCheck]()
    private var readError: Error?
    var onUpdate: ((Result<[LiveCheck], Error>) -> Void)?

    init(file: URL = URL.applicationSupportDirectory.appendingPathComponent("MK3Live/verified-live.json")) {
        self.file = file
        writer.async { [self] in
            do { saved = try JSONDecoder().decode([LiveCheck].self, from: Data(contentsOf: file)) }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile {}
            catch { readError = error; publish(.failure(error)); return }
            publish(.success(saved))
        }
    }

    private func publish(_ result: Result<[LiveCheck], Error>) {
        DispatchQueue.main.async { [weak self] in self?.onUpdate?(result) }
    }

    func record(control: String, page: String, action: String, observed: Bool = false) {
        let check = LiveCheck(control: control, page: page, action: action, observed: observed, date: Date())
        writer.async { [self] in
            guard readError == nil, !saved.contains(where: {
                $0.control == control && $0.page == page && $0.action == action && $0.observed == observed
            }) else { return }
            do {
                let next = saved + [check]
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(next).write(to: file, options: .atomic)
                saved = next
                publish(.success(next))
            } catch { publish(.failure(error)) }
        }
    }

    func finishAndWait() { writer.sync {} }
}
