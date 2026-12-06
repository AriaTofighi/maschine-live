import CoreMIDI
import Foundation

struct HostError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

public final class PerformancePort {
    private var client = MIDIClientRef()
    private var source = MIDIEndpointRef()
    public private(set) var uniqueID: MIDIUniqueID = 0

    public init(name: String = "MK3 Performance", defaults: UserDefaults = .standard) throws {
        try check(MIDIClientCreateWithBlock("MK3Live" as CFString, &client, nil))
        do {
            try check(MIDISourceCreateWithProtocol(client, name as CFString, ._1_0, &source))
            var candidate = (defaults.object(forKey: "performanceUniqueID") as? NSNumber)?.int32Value ?? 0x4d4b3350
            for _ in 0..<32 {
                var object = MIDIObjectRef()
                var type = MIDIObjectType.other
                let lookup = MIDIObjectFindByUniqueID(candidate, &object, &type)
                if candidate != 0 && (lookup == kMIDIObjectNotFound || object == source) {
                    let result = MIDIObjectSetIntegerProperty(source, kMIDIPropertyUniqueID, candidate)
                    if result == noErr {
                        try check(MIDIObjectGetIntegerProperty(source, kMIDIPropertyUniqueID, &uniqueID))
                        guard uniqueID == candidate else { throw HostError("CoreMIDI returned a different endpoint ID") }
                        defaults.set(Int(candidate), forKey: "performanceUniqueID")
                        return
                    }
                    if result != kMIDIIDNotUnique { try check(result) }
                }
                candidate = .random(in: 1...Int32.max)
            }
            throw HostError("Could not reserve a stable performance endpoint ID")
        } catch {
            MIDIClientDispose(client)
            client = 0
            throw error
        }
    }

    private func check(_ status: OSStatus) throws {
        if status != noErr { throw HostError("CoreMIDI returned \(status)") }
    }

    public func send(_ bytes: [UInt8]) throws {
        precondition(bytes.count == 3)
        var list = MIDIEventList()
        var word = UInt32(0x20000000) | UInt32(bytes[0]) << 16 | UInt32(bytes[1]) << 8 | UInt32(bytes[2])
        try withUnsafeMutablePointer(to: &list) { ptr in
            let packet = MIDIEventListInit(ptr, ._1_0)
            _ = MIDIEventListAdd(ptr, MemoryLayout<MIDIEventList>.size, packet, mach_absolute_time(), 1, &word)
            try check(MIDIReceivedEventList(source, ptr))
        }
    }

    public func sendCC(_ cc: UInt8, value: UInt8, channel: UInt8 = 0) throws {
        try send([0xB0 | (channel & 0x0F), cc & 0x7F, value & 0x7F])
    }

    public func sendPitchBend(_ value14: Int, channel: UInt8 = 0) throws {
        let clamped = max(0, min(16383, value14))
        try send([0xE0 | (channel & 0x0F), UInt8(clamped & 0x7F), UInt8((clamped >> 7) & 0x7F)])
    }

    deinit { if client != 0 { MIDIClientDispose(client) } }
}
