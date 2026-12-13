import AVFoundation
import CoreMIDI
import PadKit
import PerformanceMIDI
import XCTest
@testable import MK3LiveHost

struct MusicError: LocalizedError, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
    var errorDescription: String? { description }
}

typealias MusicSamples = [String: [UInt64]]
func musicNow() -> UInt64 { DispatchTime.now().uptimeNanoseconds }

/// The reference click only renders into a memory buffer. No physical MIDI destination or audio output.
final class OfflinePadBench {
    private let engine = AVAudioEngine()
    private let click = Click()
    private let buffer: AVAudioPCMBuffer
    private let pads = PerformancePads()
    private var client = MIDIClientRef()
    private let received = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var queue = [(UInt32, UInt64)]()
    private let suite = "local.mk3live.music.\(UUID())"

    init() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000, channels: 2))
        buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 64))
        let player = AVAudioSourceNode(format: format) { [click] _, _, frames, buffers in
            click.render(Int(frames), buffers)
            return noErr
        }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 64)
        guard engine.isInManualRenderingMode else { throw MusicError("Offline rendering unavailable") }
        try engine.start()
        try connect()
    }

    deinit {
        if client != 0 { MIDIClientDispose(client) }
        engine.stop()
        UserDefaults.standard.removePersistentDomain(forName: suite)
    }

    // Manual offline rendering is synchronous on the caller's thread.
    private final class Click {
        var gain: Float = 0
        func render(_ frames: Int, _ buffers: UnsafeMutablePointer<AudioBufferList>) {
            for buffer in UnsafeMutableAudioBufferListPointer(buffers) {
                let out = buffer.mData!.assumingMemoryBound(to: Float.self)
                for i in 0..<frames {
                    out[i] = gain * sin(Float(i) * 0.35) * (1 - Float(i) / Float(frames))
                }
            }
            gain = 0
        }
    }

    private func connect() throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.set(Int.random(in: 1...Int(Int32.max)), forKey: "performanceUniqueID")
        let output = try PerformancePort(name: suite, defaults: defaults)
        var source = MIDIObjectRef(), port = MIDIPortRef()
        var type = MIDIObjectType.other
        var hidden: Int32 = 0
        guard MIDIObjectFindByUniqueID(output.uniqueID, &source, &type) == noErr, type == .source,
              MIDIObjectSetIntegerProperty(source, kMIDIPropertyPrivate, 1) == noErr,
              MIDIObjectGetIntegerProperty(source, kMIDIPropertyPrivate, &hidden) == noErr, hidden == 1,
              MIDIClientCreateWithBlock(suite as CFString, &client, nil) == noErr else {
            throw MusicError("Private MIDI source unavailable")
        }
        let status = MIDIInputPortCreateWithProtocol(client, "Offline receiver" as CFString, ._1_0, &port) { [weak self] list, _ in
            guard let self else { return }
            for packet in list.unsafeSequence() {
                for word in packet.words() {
                    let timestamp = musicNow()
                    self.lock.withLock { self.queue.append((word, timestamp)) }
                    self.received.signal()
                }
            }
        }
        guard status == noErr, MIDIPortConnectSource(port, source, nil) == noErr else {
            throw MusicError("Cannot connect private MIDI receiver")
        }
        pads.setPort(output)
        _ = pads.bind(Array(60...75), deferWhileHeld: false)
    }

    private func edge(_ pad: Int, down: Bool) throws -> (UInt64, UInt8) {
        pads.sample(pad, pressure: down ? 1800 : 0, flags: down ? 1 : 2, hardware: true)
        guard received.wait(timeout: .now() + 1) == .success else { throw MusicError("Missing MIDI edge on pad \(pad), down=\(down)") }
        let (word, at) = lock.withLock { queue.removeFirst() }
        guard (word >> 16) & 0xf0 == (down ? 0x90 : 0x80), (word >> 8) & 127 == 60 + pad else {
            throw MusicError("Unexpected note or duplicate MIDI edge")
        }
        return (at, UInt8(word & 127))
    }

    func verifyVelocityLevels() throws {
        func expect(_ status: UInt32, _ note: UInt32, _ velocity: UInt8) throws {
            guard received.wait(timeout: .now() + 1) == .success else { throw MusicError("Missing level event") }
            let word = lock.withLock { queue.removeFirst().0 }
            XCTAssertEqual(word & 0xffffff, status << 16 | note << 8 | UInt32(velocity))
        }
        var response = PadResponse.default
        response.fixedVelocity = 79
        pads.setResponse(response)
        pads.setVelocity(.fixed)
        pads.setLevelNote(42)
        for i in 0..<16 {
            let pad = PadBank.printedIndex(i)
            pads.sample(pad, pressure: 500)
            if i > 0 {
                try expect(0x80, 42, 0)
                pads.sample(PadBank.printedIndex(i - 1), pressure: 0)
            }
            try expect(0x90, 42, UInt8(min(127, 8 * (i + 1))))
        }
        pads.setLevelNote(nil)
        pads.sample(3, pressure: 0)
        try expect(0x80, 42, 0)
        pads.sample(3, pressure: 1200)
        try expect(0x90, 63, 79)
        pads.sample(3, pressure: 0)
        try expect(0x80, 63, 0)
        XCTAssertFalse(pads.busy)
        XCTAssertTrue(lock.withLock { queue.isEmpty })
    }

    private func blockHasSound() throws -> Bool {
        guard try engine.renderOffline(64, to: buffer) == .success, buffer.frameLength == 64 else {
            throw MusicError("Audio render failed")
        }
        return (0..<64).contains { abs(buffer.floatChannelData![0][$0]) > 0.0001 }
    }

    func run(count: Int, modes: [VelocityMode], beforeHit: (() throws -> Void)? = nil) throws -> MusicSamples {
        var result = MusicSamples()
        for mode in modes {
            pads.release()
            pads.setVelocity(mode)
            for i in 0..<(count + 10) {
                let pad = i % 16
                // Rotate pads and pace fast modes so we stay outside the retrigger mask.
                if mode.windowMS < 4 { Thread.sleep(forTimeInterval: 0.004) }
                guard try !blockHasSound() else { throw MusicError("Previous note leaked into next strike") }
                if i >= 10 { try beforeHit?() }
                let start = musicNow()
                let (on, velocity) = try edge(pad, down: true)
                click.gain = Float(velocity) / 127
                guard try blockHasSound() else { throw MusicError("Silent output at strike \(i)") }
                let audio = musicNow()
                let (off, _) = try edge(pad, down: false)
                if i >= 10 {
                    result["\(mode).midi", default: []].append(on - start)
                    result["\(mode).offlineAudio", default: []].append(audio - start)
                    result["\(mode).release", default: []].append(off - audio)
                }
            }
        }
        guard !pads.busy, lock.withLock({ queue.isEmpty }) else { throw MusicError("Unexpected pending notes") }
        return result
    }
}
