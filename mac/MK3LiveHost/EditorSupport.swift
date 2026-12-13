import Foundation

typealias Schedule = (TimeInterval, @escaping () -> Void) -> Void

final class FlashMessage {
    private var revision = 0
    private var until = Date.distantPast
    private var value: (String, Bool)?

    func current(at date: Date) -> (String, Bool)? { date < until ? value : nil }

    func clear() {
        revision += 1
        value = nil
    }

    func show(_ text: String, warning: Bool = false, seconds: TimeInterval, now: Date,
              schedule: Schedule, expired: @escaping () -> Void) {
        revision += 1
        until = now.addingTimeInterval(seconds)
        value = (text, warning)
        schedule(seconds) { [weak self, revision] in
            guard let self, self.revision == revision else { return }
            self.clear()
            expired()
        }
    }
}

/// Reads are serialized. Each chunk has its own deadline and unique wire token, even across resets.
final class ReadQueue<Request, Result> {
    private var waiting = [(Request, (Result?) -> Void)]()
    private var completion: ((Result?) -> Void)?
    private(set) var request: Request?
    private(set) var token = 0
    private var delivering = false

    func enqueue(_ request: Request, completion: @escaping (Result?) -> Void, start: () -> Void) {
        waiting.append((request, completion))
        advance(start)
    }

    private func advance(_ start: () -> Void) {
        guard !delivering, completion == nil, !waiting.isEmpty else { return }
        (request, completion) = waiting.removeFirst()
        start()
    }

    func issue(_ request: Request, schedule: Schedule, timeout: @escaping () -> Void) -> Int {
        self.request = request
        token += 1
        schedule(4) { [weak self, token] in
            guard let self, self.token == token, self.request != nil else { return }
            timeout()
        }
        return token
    }

    func finish(_ result: Result?, start: () -> Void) {
        guard let completion else { return }
        self.completion = nil
        request = nil
        delivering = true
        completion(result)
        delivering = false
        advance(start)
    }

    func cancel() {
        waiting.removeAll()
        request = nil
        completion = nil
    }
}

final class SnapshotBlend<Snapshot> {
    private(set) var slots: [Snapshot?] = [nil, nil]
    private var next = 0
    private var last: Int?
    private var closeToken = 0
    private var flushToken = 0
    private var pending = false
    private(set) var isOpen = false
    private(set) var fraction = 0.0

    func store(_ snapshot: Snapshot) -> String {
        let index = next
        slots[index] = snapshot
        next = 1 - index
        return index == 0 ? "A" : "B"
    }

    func recall(schedule: Schedule, changed: @escaping () -> Void, apply: (Snapshot) -> Void) -> String {
        let index = last == 0 && slots[1] != nil ? 1 : 0
        guard let snapshot = slots[index] else { return "No snapshot yet · SHIFT + MACRO stores one" }
        close()
        last = index
        fraction = Double(index)
        isOpen = slots[1] != nil
        renew(schedule: schedule, changed: changed)
        apply(snapshot)
        return "Snapshot \(index == 0 ? "A" : "B")" + (isOpen ? " · knob 8 blends A to B" : "")
    }

    func close() {
        closeToken += 1
        flushToken += 1
        pending = false
        isOpen = false
    }

    func renew(schedule: Schedule, changed: @escaping () -> Void) {
        guard isOpen else { return }
        closeToken += 1
        schedule(4) { [weak self, closeToken] in
            guard let self, self.closeToken == closeToken else { return }
            self.close()
            changed()
        }
    }

    func turn(_ delta: Int, span: Int, schedule: Schedule, changed: @escaping () -> Void, flush: @escaping () -> Void) {
        guard isOpen, span > 0 else { return }
        fraction = max(0, min(1, fraction + Double(delta) / Double(span)))
        renew(schedule: schedule, changed: changed)
        guard !pending else { return }
        pending = true
        schedule(blendInterval) { [weak self, flushToken] in
            guard let self, self.flushToken == flushToken else { return }
            self.pending = false
            flush()
        }
    }
}

let blendInterval: TimeInterval = 0.06

struct SectionNavigator {
    struct Place {
        var section: String?
        var subpages = [String: Int]()
    }
    private var saved = [(key: String, place: Place)]()
    private var key: String?
    var place = Place()

    mutating func focus(_ newKey: String) {
        guard key != newKey else { return }
        let restored = saved.firstIndex { $0.key == newKey }.map { saved.remove(at: $0).place }
        if let key { saved.append((key, place)) }
        if saved.count > 16 { saved.removeFirst() }
        key = newKey
        place = restored ?? Place()
    }

    mutating func step(_ delta: Int, ids: [String]) {
        guard !ids.isEmpty else { return }
        let index = ids.firstIndex { $0 == place.section } ?? 0
        place.section = ids[max(0, min(ids.count - 1, index + delta))]
    }

    mutating func group(_ delta: Int, current: String, groups: [String], sections: [(String, String)]) -> Bool {
        guard let index = groups.firstIndex(of: current), groups.indices.contains(index + delta),
              let first = sections.first(where: { $0.1 == groups[index + delta] }) else { return false }
        place.section = first.0
        return true
    }

    mutating func select(_ index: Int, section: String) {
        place.section = section
        place.subpages[section] = index
    }
}

struct StepAccumulator {
    private var remainder = 0.0

    mutating func turn(_ delta: Int, span: Int, threshold: Double = 1) -> Int {
        guard span > 0 else { return 0 }
        return add(Double(delta) * 127 / Double(span), threshold: threshold)
    }

    mutating func add(_ delta: Double, threshold: Double) -> Int {
        guard threshold > 0 else { return 0 }
        remainder += delta
        let steps = Int(remainder / threshold)
        remainder -= Double(steps) * threshold
        return steps
    }
}

enum Modulation {
    static func text(_ amount: Double) -> String {
        String(format: "%+d%%", Int((amount * 100).rounded()))
    }

    static func delta(_ steps: Int, fine: Bool) -> Double { Double(steps) * (fine ? 0.0025 : 0.01) }
}
