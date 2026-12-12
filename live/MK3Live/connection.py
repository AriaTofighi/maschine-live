"""Connect and authenticate off-thread. Only nonblocking, bounded transfers run on Live's timer."""
import hashlib
import hmac
import json
from pathlib import Path
import queue
import socket
import threading
import time
import uuid


def proof(key, message):
    return hmac.new(key, message.encode("ascii"), hashlib.sha256).hexdigest()


def encode_line(message):
    return json.dumps(message, ensure_ascii=False, separators=(",", ":")).encode() + b"\n"


class Session:
    def __init__(self, session_id, incremental=False, sock=None):
        self.id = session_id
        self.incremental = incremental
        self.sock = sock
        self.incoming = bytearray()
        self.outgoing = bytearray()
        self.stalled_since = None
        self.resync = threading.Event()
        self.meter = None
        self.commands = queue.Queue(64)
        self.replies = queue.Queue(64)
        self.closed = threading.Event()

    def close(self):
        self.closed.set()

    def put_meter(self, generation, levels):
        self.meter = dict(v=1, session=self.id, kind="meter", generation=generation, levels=levels)

    def take_meter(self):
        meter, self.meter = self.meter, None
        return meter

    def reply(self, kind, **fields):
        try:
            self.replies.put_nowait(dict(v=1, session=self.id, kind=kind, **fields))
        except queue.Full:
            self.close()

    def receive(self):
        try:
            chunk = self.sock.recv(8192)
        except BlockingIOError:
            return
        if not chunk:
            self.close()
            return
        self.incoming.extend(chunk)
        *lines, tail = self.incoming.split(b"\n")
        self.incoming = tail
        if len(tail) > 8192:
            raise ValueError("oversize command")
        for line in lines:
            if len(line) > 8192:
                raise ValueError("oversize command")
            msg = json.loads(line)
            if not isinstance(msg, dict) or msg.get("v") != 1:
                raise ValueError("invalid message")
            if msg.get("session") != self.id:
                continue
            if msg.get("kind") == "command":
                self.commands.put_nowait((time.monotonic_ns(), msg))
            elif msg.get("kind") == "resync":
                self.resync.set()
            elif msg.get("kind") == "ping":
                self.reply("pong", start=msg["start"], ns=time.monotonic_ns())

    def flush(self):
        # A partial write always completes before new data can enter the buffer.
        if not self.outgoing:
            while len(self.outgoing) < 65536 and not self.replies.empty():
                self.outgoing.extend(encode_line(self.replies.get_nowait()))
            if self.meter is not None:
                self.outgoing.extend(encode_line(self.take_meter()))
        if self.outgoing:
            try:
                written = self.sock.send(self.outgoing)
            except BlockingIOError:
                now = time.monotonic()
                if self.stalled_since is None:
                    self.stalled_since = now
                elif now - self.stalled_since >= 0.4:
                    self.close()
                return
            self.stalled_since = None
            if not written:
                self.close()
            del self.outgoing[:written]


class Connection(threading.Thread):
    def __init__(self, key_file=None, port=17913):
        super().__init__(name="MK3 Live bridge", daemon=True)
        self.key_file = key_file or Path.home() / "Library/Application Support/MK3Live/bridge.key"
        self.port = port
        self.quit = threading.Event()
        self.active = None

    def run(self):
        while not self.quit.is_set():
            try:
                key = self.key_file.read_bytes()
                if len(key) != 32:
                    raise ValueError("bad key size")
                with socket.create_connection(("127.0.0.1", self.port), timeout=0.4) as sock:
                    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                    session = self.authenticate(sock, key)
                    self.active = session
                    if not self.quit.is_set():
                        session.closed.wait()
            except (OSError, ValueError, KeyError, TypeError):
                pass
            finally:
                self.active = None
            self.quit.wait(0.5)

    @staticmethod
    def authenticate(sock, key):
        nonce = str(uuid.uuid4())
        sock.sendall(encode_line(dict(v=1, kind="hello", nonce=nonce)))
        line = bytearray()
        deadline = time.monotonic() + 0.8
        while b"\n" not in line:
            chunk = sock.recv(8192)
            if not chunk or len(line) + len(chunk) > 8192 or time.monotonic() > deadline:
                raise ValueError("invalid handshake")
            line.extend(chunk)
        msg = json.loads(line)
        if not isinstance(msg, dict) or msg.get("v") != 1 or msg.get("kind") != "hello":
            raise ValueError("invalid handshake")
        sid = msg["session"]
        if not isinstance(sid, str) or not hmac.compare_digest(proof(key, "host|%s|%s" % (nonce, sid)), msg["proof"]):
            raise ValueError("invalid proof")
        sock.sendall(encode_line(dict(v=1, kind="ready", session=sid, proof=proof(key, "live|" + sid))))
        sock.setblocking(False)
        return Session(sid, incremental="delta-meter" in msg.get("features", []), sock=sock)

    def tick(self, transport, song):
        session = self.active
        if session is not None and not session.closed.is_set():
            try:
                session.receive()
            except (OSError, ValueError, TypeError, KeyError, RecursionError, queue.Full):
                session.close()
        transport.tick(session, song)
        if session is not None and not session.closed.is_set():
            try:
                session.flush()
            except (OSError, ValueError, TypeError):
                session.close()

    def stop(self):
        self.quit.set()
        session = self.active
        if session is not None:
            session.close()
        self.join(timeout=1.2)
