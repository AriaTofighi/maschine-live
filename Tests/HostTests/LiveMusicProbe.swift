import ControlLink
import Foundation
import PadKit

/// Opt-in test peer. The installed host is stopped only while this owns its local bridge.
final class LiveMusicProbe {
    private let link: LiveBridge
    private var state: LiveState?
    private var session: String?
    private var reply: CommandResult?
    private var updated: UInt64 = 0
    private var failure: String?
    private var loadDestination: Int?
    private var meterChanges = 0
    private var samples = MusicSamples()
    private let names = (0..<8).map { "MK3 Load \($0)" }

    init() throws {
        let key = URL.applicationSupportDirectory.appendingPathComponent("MK3Live/bridge.key")
        guard FileManager.default.fileExists(atPath: key.path) else { throw MusicError("Run MK3Live first") }
        link = try LiveBridge(keyURL: key)
        link.onState = { [weak self] id, state in
            guard let self else { return }
            if self.session != nil && self.session != id { self.failure = "Live session changed" }
            self.session = id
            self.state = state
            self.updated = musicNow()
        }
        link.onMeter = { [weak self] _, _, levels in
            if levels.contains(where: { $0 > 0 }) { self?.meterChanges += 1 }
        }
        link.onResult = { [weak self] result in self?.reply = result }
        link.onError = { [weak self] error in self?.failure = error }
    }

    private func checked() throws -> LiveState {
        if let failure { throw MusicError(failure) }
        guard let state, let tracks = state.tracks, tracks.map(\.name) == names,
              tracks.allSatisfy(\.isMidi), state.metronome == false,
              tracks.indices.allSatisfy({ !tracks[$0].arm || ($0 == loadDestination && state.playing == false) }),
              state.sessionRecord == false, state.looping == true else {
            let armed = state?.tracks?.indices.filter { state?.tracks?[$0].arm == true } ?? []
            let matched = state?.tracks?.map(\.name) == names
            throw MusicError("Fixture mismatch. Armed indices \(armed), track names matched \(matched), check metronome, loop and record status")
        }
        return state
    }

    private func pump() { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001)) }

    @discardableResult
    private func command(_ action: String, _ fields: LiveBridge.Message = [:], metric: String? = nil,
                         until: (LiveState) -> Bool) throws -> LiveState {
        _ = try checked()
        reply = nil
        let start = musicNow()
        link.command(action, session: session, fields: fields)
        while musicNow() - start < 10_000_000_000 {
            pump()
            let next = try checked()
            if let result = reply {
                guard result.ok && result.action == action else { throw MusicError(result.message ?? "Rejected \(action)") }
                if updated >= start && until(next) {
                    if let metric { samples[metric, default: []].append(updated - start) }
                    return next
                }
            }
        }
        throw MusicError("No confirmed \(metric ?? action) feedback. \(state?.loadNotice?.text ?? "")")
    }

    private func page(_ name: String, measure: Bool = true) throws {
        try command("page.mode", ["mode": name], metric: measure ? "mode." + name : nil) { $0.page?.mode == name }
    }

    private func select(_ index: Int, measure: Bool = true) throws {
        try command("track.select", ["index": index], metric: measure ? "track.midi" : nil) { $0.selected == names[index] }
    }

    private func workload(_ count: Int) throws {
        try page("Mixer", measure: false)
        defer {
            if let current = try? checked(), current.playing == true {
                _ = try? command("transport.stop") { $0.playing == false }
            }
        }
        try command("transport.play") { $0.playing == true }
        let deadline = musicNow() + 4_000_000_000
        while meterChanges < 2 && musicNow() < deadline { pump() }
        guard meterChanges >= 2 else { throw MusicError("No changing mixer signal in the silent Set") }
        let concurrent = PadWorker()
        try concurrent.start(count)
        for i in 0..<count {
            guard try checked().playing == true else { throw MusicError("Playback interrupted") }
            concurrent.strike()
            try select(1 - i % 2)
            let modes = ["Device", "Keys", "Chords", "Step", "Session", "Channel", "Arrange", "Browser", "Drum", "Mixer"]
            let mode = modes[i % modes.count]
            try page(mode)
            if mode == "Browser" {
                for direction in [1, -1] {
                    guard let page = state?.page else { throw MusicError("Missing Browser") }
                    try command("page.axis", ["generation": page.generation, "delta": direction],
                                metric: "browser.navigate") { $0.page?.mode == "Browser" && $0.page?.title != page.title }
                }
            }
        }
        samples.merge(try concurrent.finish()) { a, b in a + b }
        guard try checked().playing == true else { throw MusicError("Playback interrupted") }
        try command("transport.stop") { $0.playing == false }
    }

    private func loads(_ count: Int, pigments: Bool) throws {
        let index = pigments ? 7 : 6
        try select(index, measure: false)
        try page("Device", measure: false)
        guard state?.synth == nil, state?.pigments == nil, state?.page?.title == "No Device" else {
            throw MusicError("Reopen a fresh MK3 Load Set before loading instruments")
        }
        // Live automatically arms an empty MIDI track when its first instrument arrives.
        // Permit only this destination, only after checking it empty and only while stopped.
        loadDestination = index
        for i in 0..<count {
            let current = try checked()
            guard current.playing == false, current.selected == names[index], current.page?.mode == "Device" else {
                throw MusicError("Load destination changed")
            }
            if pigments {
                let rack = "MK3 Pigments " + (i.isMultiple(of: 2) ? "A" : "B")
                let parts = ["Presets", "Instruments", "MK3Live Pigments", "_Scratch", rack + ".adg"]
                try command("browser.load_file", ["parts": parts, "targetTrack": names[index], "rackName": rack],
                            metric: i == 0 ? "pigments.first" : "pigments.switch") { next in
                    next.loadNotice?.id != current.loadNotice?.id && next.pigments?.track == self.names[index]
                        && next.pigments?.rack == rack && (next.pigments?.count ?? 0) > 1
                }
            } else {
                let cls = i.isMultiple(of: 2) ? "Drift" : "InstrumentVector"
                try command("synth.insert", ["cls": cls, "token": i+1], metric: "load." + cls) { next in
                    next.synthLoad?.token == i+1 && next.synthLoad?.status == "done" && next.synth?.cls == cls
                        && next.synth?.id == next.synthLoad?.id && next.synth?.track == self.names[index]
                        && (next.synth?.count ?? 0) > 1
                }
            }
        }
        if try checked().tracks?[index].arm == true {
            try command("track.arm", ["index": index]) { $0.tracks?[index].arm == false }
        }
        loadDestination = nil
        try select(0, measure: false)
    }

    func run(mode: String, count: Int) throws -> MusicSamples {
        try link.start()
        defer { link.stop() }
        let deadline = musicNow() + 15_000_000_000
        while state == nil && failure == nil && musicNow() < deadline { pump() }
        let initial = try checked()
        guard initial.playing == false, initial.selected == names[0] else {
            throw MusicError("Stop playback and select the first fixture track")
        }
        switch mode {
        case "workload": try workload(count)
        case "instruments", "pigments":
            guard (2...12).contains(count) else { throw MusicError("Use 2–12 loads") }
            try loads(count, pigments: mode == "pigments")
        default: throw MusicError("Unknown trial")
        }
        return samples
    }
}

private final class PadWorker {
    private let group = DispatchGroup()
    private let ready = DispatchSemaphore(value: 0)
    private let trigger = DispatchSemaphore(value: 0)
    private var result: Result<MusicSamples, Error> = .success([:])

    func start(_ count: Int) throws {
        DispatchQueue.global(qos: .userInitiated).async(group: group) { [self] in
            var warmed = false
            result = Result {
                try OfflinePadBench().run(count: count, modes: [.peak4ms]) {
                    if !warmed {
                        warmed = true
                        self.ready.signal()
                    }
                    guard self.trigger.wait(timeout: .now() + 2) == .success else {
                        throw MusicError("Live stopped issuing selections")
                    }
                }
            }
            if !warmed { ready.signal() }
        }
        guard ready.wait(timeout: .now() + 5) == .success else { throw MusicError("Pad warmup timed out") }
    }

    func strike() { trigger.signal() }
    func finish() throws -> MusicSamples {
        group.wait()
        return try result.get()
    }
}
