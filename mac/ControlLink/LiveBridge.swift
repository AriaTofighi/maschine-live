import CryptoKit
import Foundation
import Network
import PanelKit
import PadKit

/// The Remote Script's reply to one command.
public struct CommandResult {
    public let action: String
    public let ok: Bool
    public let message: String?
    public let retry: Bool
    public let fields: LiveBridge.Message

    public init(action: String, ok: Bool, message: String?, retry: Bool, fields: LiveBridge.Message) {
        self.action = action
        self.ok = ok
        self.message = message
        self.retry = retry
        self.fields = fields
    }
}

/// One ordered control connection. Performance MIDI bypasses this queue.
public final class LiveBridge {
    public typealias Message = [String: Any]
    /// Set only around a physical input handler. Keep attribution local to the host.
    @TaskLocal public static var hardwareReceivedNS: UInt64?
    @TaskLocal public static var hardwareOrigin: [String: String]?
    public var onSession: ((String?) -> Void)?
    public var onSnapshot: ((Message) -> Void)?
    public var onDecodedSnapshot: ((Message, DrumLayout?, ControlPage?) -> Void)?
    public var onMeter: ((String, Int, [Int]) -> Void)?
    public var onState: ((String, LiveState) -> Void)?
    public var onUpdate: ((String, LiveState, Set<LiveState.Field>) -> Void)?
    private let decoder = JSONDecoder()
    private var decoded: LiveState?
    private var revision: Int?
    public var onPublication: ((UInt64?, UInt64, LiveState) -> Void)?
    public var onClockOffset: ((Double) -> Void)?
    private var ping: UInt64?
    public var onTiming: ((Message) -> Void)?
    /// A finished command: its action, outcome, optional explanation, whether Live asked for a retry,
    /// and the fields it was sent with.
    public var onResult: ((CommandResult) -> Void)?
    public var onError: ((String) -> Void)?

    private let queue = DispatchQueue(label: "mk3live.bridge")
    private var listener: NWListener?
    private var peer: NWConnection?
    private var buffer = Data()
    private var pendingSends = 0
    private var session: String?
    private var authenticated = false
    private var nextID = 0
    private var outgoing = [Message]()
    private var inflight = [Int: Message]()
    private var state: Message?
    private var levels: (generation: Int, meters: [Int])?
    private var awaitingSnapshot = false
    private let key: SymmetricKey

    public var onListening: ((UInt16) -> Void)?

    public init(keyURL: URL) throws {
        let fs = FileManager.default
        try fs.createDirectory(at: keyURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        if !fs.fileExists(atPath: keyURL.path) {
            let fresh = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            guard fs.createFile(atPath: keyURL.path, contents: fresh, attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteNoPermission) }
        }
        let bytes = try Data(contentsOf: keyURL)
        guard bytes.count == 32 else { throw CocoaError(.fileReadCorruptFile) }
        key = SymmetricKey(data: bytes)
    }

    public func start(port: UInt16 = 17913) throws {
        let options = NWProtocolTCP.Options()
        options.noDelay = true
        let params = NWParameters(tls: nil, tcp: options)
        params.requiredInterfaceType = .loopback
        guard let port = NWEndpoint.Port(rawValue: port) else { throw CocoaError(.coderInvalidValue) }
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        let server = try NWListener(using: params)
        listener = server
        server.stateUpdateHandler = { [weak self, weak server] state in
            if case .ready = state, let port = server?.port?.rawValue {
                DispatchQueue.main.async { self?.onListening?(port) }
            }
            if case .failed(let error) = state { self?.report(error.localizedDescription) }
        }
        server.newConnectionHandler = { [weak self] in self?.accept($0) }
        server.start(queue: queue)
    }

    private func report(_ reason: String) {
        DispatchQueue.main.async { self.onError?(reason) }
    }

    private func accept(_ connection: NWConnection) {
        guard peer == nil else { connection.cancel(); return }
        peer = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.peer === connection else { return }
            switch state {
            case .failed, .cancelled: self.closePeer()
            default: break
            }
        }
        connection.start(queue: queue)
        receive(connection)
        queue.asyncAfter(deadline: .now() + 2) { [weak self, weak connection] in
            guard let self, let connection, self.peer === connection, !self.authenticated else { return }
            self.closePeer()
        }
    }

    private func closePeer() {
        let old = peer
        peer = nil
        session = nil
        buffer.removeAll()
        pendingSends = 0
        authenticated = false
        nextID = 0
        outgoing.removeAll()
        inflight.removeAll()
        state = nil
        decoded = nil
        revision = nil
        levels = nil
        awaitingSnapshot = false
        old?.cancel()
        DispatchQueue.main.async { self.onSession?(nil) }
    }

    private func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, done, error in
            guard let self, self.peer === connection else { return }
            if let data { self.buffer.append(data) }
            while let end = self.buffer.firstIndex(of: 10) {
                let line = self.buffer.prefix(upTo: end)
                guard line.count <= 65536,
                      let msg = try? self.decoder.decode(WireMessage.self, from: line) else {
                    self.closePeer(); return
                }
                self.buffer.removeSubrange(...end)
                guard self.handle(msg, line: line) else { self.closePeer(); return }
            }
            if done || error != nil || self.buffer.count > 65536 { self.closePeer() }
            else { self.receive(connection) }
        }
    }

    private func proof(_ text: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key).map { String(format: "%02x", $0) }.joined()
    }

    private func handle(_ msg: WireMessage, line: Data) -> Bool {
        guard msg.v == 1 else { return false }
        let kind = msg.kind
        if session == nil {
            guard kind == "hello", let nonce = msg.nonce, UUID(uuidString: nonce) != nil else { return false }
            let id = UUID().uuidString
            session = id
            write(["kind":"hello", "session":id, "features":["delta-meter"], "proof":proof("host|\(nonce)|\(id)")])
        } else if !authenticated {
            guard let id = session, kind == "ready", msg.session == id,
                  msg.proof == proof("live|\(id)") else { return false }
            authenticated = true
            let start = DispatchTime.now().uptimeNanoseconds
            ping = start
            write(["kind":"ping", "session":id, "start":start])
            DispatchQueue.main.async { self.onSession?(id) }
        } else {
            guard msg.session == session else { return false }
            if kind == "pong", let start = ping, msg.start == start, let remote = msg.ns {
                ping = nil
                let delta = Double(start) + Double(DispatchTime.now().uptimeNanoseconds - start) / 2 - Double(remote)
                DispatchQueue.main.async { self.onClockOffset?(delta) }
            }
            switch kind {
            case "snapshot":
                decoded = msg.fields
                revision = msg.revision
                awaitingSnapshot = false
                publish(msg, line: line)
            case "delta":
                guard !awaitingSnapshot else { break }
                guard let base = msg.base, base == self.revision, base < Int.max,
                      let revision = msg.revision, revision == base + 1,
                      let changes = msg.fields else {
                    awaitingSnapshot = true
                    write(["kind": "resync", "session": session!])
                    break
                }
                decoded?.apply(changes, changed: msg.changed)
                self.revision = revision
                publish(msg, line: line)
            case "meter":
                if let generation = msg.generation, let values = msg.levels, values.count <= 8 {
                    levels = (generation, values)
                    if let sid = session, decoded?.page?.applyMeters(values, generation: generation) == true {
                        DispatchQueue.main.async { self.onMeter?(sid, generation, values) }
                    }
                    if onSnapshot != nil { publishRaw() }
                }
            case "result":
                if let id = msg.id, let command = inflight.removeValue(forKey: id) {
                    let action = command["action"] as? String ?? "command"
                    var trace: Message = ["kind": kind, "id": id, "v": msg.v]
                    trace["session"] = msg.session
                    trace["ok"] = msg.ok
                    trace["message"] = msg.message
                    trace["arrivedNs"] = msg.arrivedNs
                    trace["applyNs"] = msg.applyNs
                    trace["finishNs"] = msg.finishNs
                    trace["depth"] = msg.depth
                    trace["benchmark"] = command["benchmark"]
                    trace["hardwareReceivedNs"] = command["_receivedNs"]
                    trace["hardware"] = command["_hardware"]
                    trace["mode"] = command["mode"]
                    trace["action"] = action
                    trace["sentNs"] = command["sentNs"]
                    trace["returnedNs"] = DispatchTime.now().uptimeNanoseconds
                    let result = trace
                    DispatchQueue.main.async { self.onTiming?(result) }
                    if Self.isNudge(action), !hasInflightNudge { flush() }
                    if msg.ok == false && msg.retry != true && (msg.message?.isEmpty ?? true) {
                        report("Live rejected " + action)
                    }
                    let outcome = CommandResult(action: action, ok: msg.ok ?? false, message: msg.message,
                                                retry: msg.retry == true, fields: command)
                    DispatchQueue.main.async { self.onResult?(outcome) }
                }
            default: break
            }
        }
        return true
    }

    private func publish(_ msg: WireMessage, line: Data) {
        if msg.changed.contains(.page), let levels { decoded?.page?.applyMeters(levels.meters, generation: levels.generation) }
        if let session, let decoded, onUpdate != nil || onState != nil {
            let changed = msg.changed
            DispatchQueue.main.async { [onState, onUpdate, onPublication, ns = msg.ns, start = msg.start] in
                if let ns { onPublication?(start, ns, decoded) }
                onUpdate?(session, decoded, changed)
                onState?(session, decoded)
            }
        }
        // Legacy dictionary observers can still inspect arbitrary fields from older scripts.
        guard onSnapshot != nil || onDecodedSnapshot != nil,
              let raw = (try? JSONSerialization.jsonObject(with: line)) as? Message else { return }
        if msg.kind == "snapshot" { state = raw }
        else if let changes = raw["changes"] as? Message {
            state?.merge(changes) { _, new in new }
            state?["revision"] = msg.revision
        }
        if let receiver = onDecodedSnapshot, let state, let decoded {
            DispatchQueue.main.async { receiver(state, decoded.drums, decoded.page) }
        }
        if onSnapshot != nil { publishRaw() }
    }

    private func publishRaw() {
        guard var current = state else { return }
        if let levels, var page = current["page"] as? Message, page["mode"] as? String == "Mixer",
           page["generation"] as? Int == levels.generation, var rows = page["rows"] as? [Message],
           rows.count == levels.meters.count {
            for index in rows.indices { rows[index]["meter"] = levels.meters[index] }
            page["rows"] = rows
            current["page"] = page
        }
        let snapshot = current
        DispatchQueue.main.async { self.onSnapshot?(snapshot) }
    }

    private func write(_ msg: Message) {
        guard let peer else { return }
        guard pendingSends < 64 else { closePeer(); return }
        var msg = msg
        msg["v"] = 1
        guard var data = try? JSONSerialization.data(withJSONObject: msg) else { return }
        data.append(10)
        pendingSends += 1
        peer.send(content: data, completion: .contentProcessed { [weak self, weak peer] error in
            guard let self, let peer, self.peer === peer else { return }
            self.pendingSends -= 1
            if error != nil { self.closePeer() }
        })
    }

    public func transport(_ action: String, session expected: String?) {
        command(action, session: expected, fields: [:])
    }

    public func command(_ action: String, session expected: String?, fields: Message) {
        let origin = Self.hardwareOrigin
        let received = Self.hardwareReceivedNS
        queue.async { [self] in
            guard self.authenticated, let id = self.session, id == expected else { return }
            if ["gesture.held", "page.held", "sound.held", "transport.auto_held"].contains(action) {
                // While Live is busy, a single queued renewal for this gesture is sufficient.
                if self.inflight.values.contains(where: {
                    $0["action"] as? String == action && $0["gesture"] as? String == fields["gesture"] as? String
                }) { return }
            }
            var message = fields
            message["_hardware"] = origin
            message["_receivedNs"] = received
            message["kind"] = "command"
            message["session"] = id
            message["action"] = action
            let nudge = Self.isNudge(action)
            if nudge, let last = self.outgoing.last, let merged = Self.combined(last, message) {
                self.outgoing[self.outgoing.count-1] = merged
                return
            }
            guard self.outgoing.count < 64 else {
                self.report("Control queue full. Reconnecting to refresh Live state.")
                self.closePeer()
                return
            }
            self.outgoing.append(message)
            if !nudge || !self.hasInflightNudge { self.flush() }
        }
    }

    private static func isNudge(_ action: String?) -> Bool {
        action == "parameter.nudge" || action == "page.nudge"
    }

    private var hasInflightNudge: Bool {
        inflight.values.contains { Self.isNudge($0["action"] as? String) }
    }

    static func combined(_ first: Message, _ next: Message) -> Message? {
        guard let a = first["delta"] as? Int, let b = next["delta"] as? Int,
              a.signum() == b.signum(), (-1024...1024).contains(a), (-1024...1024).contains(b),
              abs(a + b) <= 1024 else { return nil }
        var lhs = first, rhs = next
        lhs.removeValue(forKey: "delta")
        rhs.removeValue(forKey: "delta")
        let firstReceived = lhs.removeValue(forKey: "_receivedNs")
        rhs.removeValue(forKey: "_receivedNs")
        guard NSDictionary(dictionary: lhs).isEqual(to: rhs) else { return nil }
        lhs["_receivedNs"] = firstReceived
        lhs["delta"] = a + b
        return lhs
    }

    private func flush() {
        let commands = outgoing
        outgoing.removeAll(keepingCapacity: true)
        guard inflight.count + commands.count <= 64 else {
            report("Control queue full. Reconnecting to refresh Live state.")
            closePeer()
            return
        }
        for var command in commands {
            nextID += 1
            command["id"] = nextID
            command["sentNs"] = DispatchTime.now().uptimeNanoseconds
            inflight[nextID] = command
            command.removeValue(forKey: "_hardware")
            command.removeValue(forKey: "_receivedNs")
            write(command)
        }
    }

    public func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            closePeer()
        }
    }
}
