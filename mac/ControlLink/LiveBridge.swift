import CryptoKit
import Foundation
import Network
import PanelKit
import PadKit

/// One ordered control connection. Performance MIDI bypasses this queue.
public final class LiveBridge {
    public typealias Message = [String: Any]
    public var onSession: ((String?) -> Void)?
    public var onSnapshot: ((Message) -> Void)?
    public var onDecodedSnapshot: ((Message, DrumLayout?, ControlPage?) -> Void)?
    public var onMeter: ((String, Int, [Int]) -> Void)?
    private var drums: DrumLayout?
    private var page: ControlPage?
    public var onClockOffset: ((Double) -> Void)?
    private var ping: UInt64?
    public var onTiming: ((Message) -> Void)?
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
        let params = NWParameters.tcp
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
        drums = nil
        page = nil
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
                      let msg = (try? JSONSerialization.jsonObject(with: line)) as? Message else {
                    self.closePeer(); return
                }
                self.buffer.removeSubrange(...end)
                guard self.handle(msg) else { self.closePeer(); return }
            }
            if done || error != nil || self.buffer.count > 65536 { self.closePeer() }
            else { self.receive(connection) }
        }
    }

    private func proof(_ text: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key).map { String(format: "%02x", $0) }.joined()
    }

    private func handle(_ msg: Message) -> Bool {
        guard msg["v"] as? Int == 1, let kind = msg["kind"] as? String else { return false }
        if session == nil {
            guard kind == "hello", let nonce = msg["nonce"] as? String, UUID(uuidString: nonce) != nil else { return false }
            let id = UUID().uuidString
            session = id
            write(["kind":"hello", "session":id, "features":["delta-meter"], "proof":proof("host|\(nonce)|\(id)")])
        } else if !authenticated {
            guard let id = session, kind == "ready", msg["session"] as? String == id,
                  msg["proof"] as? String == proof("live|\(id)") else { return false }
            authenticated = true
            let start = DispatchTime.now().uptimeNanoseconds
            ping = start
            write(["kind":"ping", "session":id, "start":start])
            DispatchQueue.main.async { self.onSession?(id) }
        } else {
            guard msg["session"] as? String == session else { return false }
            if kind == "pong", let start = ping, msg["start"] as? UInt64 == start, let remote = msg["ns"] as? UInt64 {
                ping = nil
                let delta = Double(start) + Double(DispatchTime.now().uptimeNanoseconds - start) / 2 - Double(remote)
                DispatchQueue.main.async { self.onClockOffset?(delta) }
            }
            switch kind {
            case "snapshot":
                state = msg
                awaitingSnapshot = false
                publish(changed: msg, full: true)
            case "delta":
                guard !awaitingSnapshot else { break }
                guard let base = msg["base"] as? Int, base == state?["revision"] as? Int,
                      let revision = msg["revision"] as? Int, revision == base + 1,
                      let changes = msg["changes"] as? Message else {
                    awaitingSnapshot = true
                    write(["kind": "resync", "session": session!])
                    break
                }
                state?.merge(changes) { _, new in new }
                state?["revision"] = revision
                publish(changed: changes)
            case "meter":
                if let generation = msg["generation"] as? Int, let values = msg["levels"] as? [Int], values.count <= 8 {
                    levels = (generation, values)
                    if let sid = session, page?.applyMeters(values, generation: generation) == true {
                        DispatchQueue.main.async { self.onMeter?(sid, generation, values) }
                    }
                    if onSnapshot != nil { publishRaw() }
                }
            case "result":
                if let id = msg["id"] as? Int, let command = inflight.removeValue(forKey: id) {
                    let action = command["action"] as? String ?? "command"
                    var trace = msg
                    trace["action"] = action
                    trace["sentNs"] = command["sentNs"]
                    trace["returnedNs"] = DispatchTime.now().uptimeNanoseconds
                    let result = trace
                    DispatchQueue.main.async { self.onTiming?(result) }
                    if msg["ok"] as? Bool == false { report("Live rejected " + action) }
                }
            default: break
            }
        }
        return true
    }

    private func decode<T: Decodable>(_ type: T.Type, from raw: Any?) -> T? {
        guard let raw = raw as? Message, let bytes = try? JSONSerialization.data(withJSONObject: raw) else { return nil }
        return try? JSONDecoder().decode(type, from: bytes)
    }

    private func publish(changed: Message, full: Bool = false) {
        if let receiver = onDecodedSnapshot, let current = state {
            if full || changed["drums"] != nil { drums = decode(DrumLayout.self, from: changed["drums"]) }
            if full || changed["page"] != nil {
                page = decode(ControlPage.self, from: changed["page"])
                if let levels { page?.applyMeters(levels.meters, generation: levels.generation) }
            }
            let layout = drums, controls = page
            DispatchQueue.main.async { receiver(current, layout, controls) }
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
        queue.async { [self] in
            guard self.authenticated, let id = self.session, id == expected else { return }
            if action == "gesture.held" || action == "page.held" {
                // While Live is busy, a single queued renewal for this gesture is sufficient.
                if self.inflight.values.contains(where: {
                    $0["action"] as? String == action && $0["gesture"] as? String == fields["gesture"] as? String
                }) { return }
            }
            var message = fields
            message["kind"] = "command"
            message["session"] = id
            message["action"] = action
            let nudge = action == "parameter.nudge" || action == "page.nudge"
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
            if !nudge { self.flush() }
            else if self.outgoing.count == 1 {
                self.queue.asyncAfter(deadline: .now() + .milliseconds(2)) { [weak self] in
                    if self?.session == id { self?.flush() }
                }
            }
        }
    }

    static func combined(_ first: Message, _ next: Message) -> Message? {
        guard let a = first["delta"] as? Int, let b = next["delta"] as? Int,
              a.signum() == b.signum(), (-1024...1024).contains(a), (-1024...1024).contains(b),
              abs(a + b) <= 1024 else { return nil }
        var lhs = first, rhs = next
        lhs.removeValue(forKey: "delta")
        rhs.removeValue(forKey: "delta")
        guard NSDictionary(dictionary: lhs).isEqual(to: rhs) else { return nil }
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
