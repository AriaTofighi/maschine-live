import json
import socket
import threading
import unittest

import virtual_live  # Load the Remote Script package outside Ableton.
from MK3Live.connection import Connection, proof


class WorkerWakeTests(unittest.TestCase):
    def test_burst_and_meter_drain_without_further_host_input(self):
        connection = Connection()
        peer, worker = socket.socketpair()
        reader, writer = socket.socketpair()
        with peer, worker, reader, writer, peer.makefile("rb") as stream:
            peer.settimeout(2)
            writer.setblocking(False)
            connection.wake_writer = writer
            thread = threading.Thread(target=connection.exchange, args=(worker, b"test", reader))
            thread.start()
            try:
                hello = json.loads(stream.readline())
                auth = proof(b"test", "host|%s|bench" % hello["nonce"])
                peer.sendall(json.dumps(dict(v=1, kind="hello", session="bench", proof=auth)).encode() + b"\n")
                self.assertEqual(json.loads(stream.readline())["kind"], "ready")
                # A ping round-trip also ensures the worker published its authenticated Session.
                peer.sendall(b'{"v":1,"kind":"ping","session":"bench","start":5}\n')
                self.assertEqual(json.loads(stream.readline())["kind"], "pong")
                session = connection.active
                for i in range(48):
                    session.reply("result", id=i, ok=True)
                session.put_meter(7, [2, 3])
                messages = [json.loads(stream.readline()) for _ in range(49)]
                self.assertEqual([m["id"] for m in messages if m["kind"] == "result"], list(range(48)))
                self.assertEqual([m["levels"] for m in messages if m["kind"] == "meter"], [[2, 3]])
                session.close()
                thread.join(1)
                self.assertFalse(thread.is_alive())
            finally:
                connection.quit.set()
                connection.wake()
                thread.join(2)
