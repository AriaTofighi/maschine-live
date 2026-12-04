"""The worker owns TCP and key-file I/O. Producers signal it through a nonblocking local wake socket."""
import hashlib
import hmac
import json
from pathlib import Path
import queue
import select
import socket
import threading
import time
import uuid


def proof(key, message):
    return hmac.new(key, message.encode("ascii"), hashlib.sha256).hexdigest()


class Session:
    def __init__(self, session_id, incremental=False, wake=lambda: None):
        self.wake = wake
        self.id = session_id
        self.incremental = incremental
        self.resync = threading.Event()
        self.meter_lock = threading.Lock()
        self.meter = None
        self.commands = queue.Queue(64)
        self.replies = queue.Queue(64)
        self.closed = threading.Event()

    def close(self):
        self.closed.set()
        self.wake()

    def put_meter(self, generation, levels):
        with self.meter_lock:
            self.meter = dict(v=1, session=self.id, kind="meter", generation=generation, levels=levels)
        self.wake()

    def take_meter(self):
        with self.meter_lock:
            meter, self.meter = self.meter, None
            return meter

    def reply(self, kind, **fields):
        try:
            self.replies.put_nowait(dict(v=1, session=self.id, kind=kind, **fields))
        except queue.Full:
            self.closed.set()
        self.wake()


class Connection(threading.Thread):
    def __init__(self, key_file=None, port=17913):
        super().__init__(name="MK3 Live bridge", daemon=True)
        self.key_file = key_file or Path.home() / "Library/Application Support/MK3Live/bridge.key"
        self.port = port
        self.quit = threading.Event()
        self.active = None
        self.wake_writer = None

    def wake(self):
        writer = self.wake_writer
        if writer is not None:
            try:
                writer.send(b"w")
            except OSError:
                pass  # A full pipe is already readable, or the worker is exiting.

    def run(self):
        reader, writer = socket.socketpair()
        with reader, writer:
            writer.setblocking(False)
            self.wake_writer = writer
            try:
                self.connect_loop(reader)
            finally:
                self.wake_writer = None

    def connect_loop(self, reader):
        while not self.quit.is_set():
            try:
                key = self.key_file.read_bytes()
                if len(key) != 32:
                    raise ValueError("bad key size")
                with socket.create_connection(("127.0.0.1", self.port), timeout=0.4) as sock:
                    sock.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
                    self.exchange(sock, key, reader)
            except (OSError, ValueError, KeyError, TypeError, queue.Full):
                pass
            finally:
                old = self.active
                if old:
                    old.closed.set()
                self.active = None
            self.quit.wait(0.5)

    def exchange(self, sock, key, reader):
        def encode_line(msg):
            return json.dumps(msg, ensure_ascii=False, separators=(",", ":")).encode() + b"\n"

        def send(msg):
            sock.sendall(encode_line(msg))

        nonce = str(uuid.uuid4())
        send(dict(v=1, kind="hello", nonce=nonce))
        pending = bytearray()
        session = None
        while not self.quit.is_set() and not (session and session.closed.is_set()):
            if session:
                batch = []
                for _ in range(32):
                    try:
                        batch.append(encode_line(session.replies.get_nowait()))
                    except queue.Empty:
                        break
                meter = session.take_meter()
                if meter is not None:
                    batch.append(encode_line(meter))
                if batch:
                    sock.sendall(b"".join(batch))
            timeout = 0.4 if session is None else (0 if not session.replies.empty() else None)
            ready, _, _ = select.select([sock, reader], [], [], timeout)
            if reader in ready:
                reader.recv(4096)
            if sock not in ready:
                if not ready and session is None:
                    return
                continue
            chunk = sock.recv(8192)
            if not chunk:
                return
            pending.extend(chunk)
            while b"\n" in pending:
                line, _, tail = pending.partition(b"\n")
                pending = tail
                if len(line) > 8192:
                    return
                msg = json.loads(line)
                if not isinstance(msg, dict) or msg.get("v") != 1:
                    return
                if session is None:
                    sid = msg.get("session")
                    if (msg.get("kind") != "hello" or not isinstance(sid, str) or
                            not hmac.compare_digest(proof(key, "host|%s|%s" % (nonce, sid)), msg["proof"])):
                        return
                    session = Session(sid, incremental="delta-meter" in msg.get("features", []), wake=self.wake)
                    send(dict(v=1, kind="ready", session=sid, proof=proof(key, "live|" + sid)))
                    self.active = session
                elif msg.get("session") == session.id and msg.get("kind") == "ping":
                    send(dict(v=1, kind="pong", session=session.id, start=msg["start"], ns=time.monotonic_ns()))
                elif msg.get("session") == session.id and msg.get("kind") == "resync":
                    session.resync.set()
                elif msg.get("session") == session.id and msg.get("kind") == "command":
                    session.commands.put_nowait((time.monotonic(), msg))
            if len(pending) > 8192:
                return

    def stop(self):
        self.quit.set()
        self.wake()
        session = self.active
        if session is not None:
            session.closed.set()
        self.join(timeout=1.2)
