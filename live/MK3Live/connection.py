"""All socket and key file access stays on this thread."""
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
    def __init__(self, session_id, incremental=False):
        self.id = session_id
        self.incremental = incremental
        self.resync = threading.Event()
        self.meter_lock = threading.Lock()
        self.meter = None
        self.commands = queue.Queue(64)
        self.replies = queue.Queue(64)
        self.closed = threading.Event()

    def put_meter(self, generation, levels):
        with self.meter_lock:
            self.meter = dict(v=1, session=self.id, kind="meter", generation=generation, levels=levels)

    def take_meter(self):
        with self.meter_lock:
            meter, self.meter = self.meter, None
            return meter

    def reply(self, kind, **fields):
        try:
            self.replies.put_nowait(dict(v=1, session=self.id, kind=kind, **fields))
        except queue.Full:
            self.closed.set()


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
                    self.exchange(sock, key)
            except (OSError, ValueError, KeyError, TypeError, queue.Full):
                pass
            finally:
                old = self.active
                if old:
                    old.closed.set()
                self.active = None
            self.quit.wait(0.5)

    def exchange(self, sock, key):
        def send(msg):
            sock.sendall(json.dumps(msg, ensure_ascii=False, separators=(",", ":")).encode() + b"\n")

        nonce = str(uuid.uuid4())
        send(dict(v=1, kind="hello", nonce=nonce))
        pending = bytearray()
        session = None
        while not self.quit.is_set() and not (session and session.closed.is_set()):
            if session:
                for _ in range(32):
                    try:
                        send(session.replies.get_nowait())
                    except queue.Empty:
                        break
                meter = session.take_meter()
                if meter is not None:
                    send(meter)
            if not select.select([sock], [], [], 0.008 if session else 0.4)[0]:
                if not session:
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
                    session = Session(sid, incremental="delta-meter" in msg.get("features", []))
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
        session = self.active
        if session is not None:
            session.closed.set()
        self.join(timeout=1.2)
