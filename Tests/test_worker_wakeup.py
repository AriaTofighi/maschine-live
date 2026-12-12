import json
import socket
import unittest
from unittest.mock import Mock, patch

import virtual_live
from MK3Live.connection import Connection, Session, encode_line


class BridgePumpTests(unittest.TestCase):
    def setUp(self):
        self.peer, self.worker = socket.socketpair()
        self.addCleanup(self.peer.close)
        self.addCleanup(self.worker.close)
        self.worker.setblocking(False)
        self.peer.settimeout(1)
        self.connection = Connection()
        self.session = self.connection.active = Session("bench", sock=self.worker)
        self.transport = Mock()

    def tick(self):
        self.connection.tick(self.transport, None)

    def test_burst_and_meter_drain_without_further_host_input(self):
        for i in range(48):
            self.session.reply("result", id=i, ok=True)
        self.session.put_meter(7, [1, 0])
        self.session.put_meter(7, [2, 3])
        self.tick()
        with self.peer.makefile("rb") as stream:
            messages = [json.loads(stream.readline()) for _ in range(49)]
        self.assertEqual([m["id"] for m in messages if m["kind"] == "result"], list(range(48)))
        self.assertEqual([m["levels"] for m in messages if m["kind"] == "meter"], [[2, 3]])

    def test_fragmented_input_and_stale_session(self):
        line = encode_line(dict(v=1, kind="command", session="bench", id=1))
        self.peer.sendall(line[:-1])
        self.tick()
        self.assertTrue(self.session.commands.empty())
        self.peer.sendall(b"\n" + line.replace(b"bench", b"stale") + line.replace(b"command", b"resync"))
        self.tick()
        arrival, command = self.session.commands.get_nowait()
        self.assertIsInstance(arrival, int)
        self.assertEqual(command["id"], 1)
        self.assertTrue(self.session.commands.empty())
        self.assertTrue(self.session.resync.is_set())

    def test_partial_write_and_backpressure_preserve_order(self):
        sock = self.session.sock = Mock()
        sock.send.side_effect = [3, BlockingIOError(), 1000, 1000]
        self.session.reply("result", id=1)
        self.session.flush()
        remaining = bytes(self.session.outgoing)
        self.session.reply("result", id=2)
        self.session.flush()
        self.assertEqual(self.session.outgoing, remaining)
        self.session.flush()
        self.assertFalse(self.session.outgoing)
        self.assertEqual(self.session.replies.qsize(), 1)
        self.session.flush()
        self.assertTrue(self.session.replies.empty())

    def test_stalled_peer_closes_without_blocking_or_discarding_a_partial_frame(self):
        self.session.sock = Mock()
        self.session.sock.send.side_effect = BlockingIOError()
        self.session.reply("result", id=1)
        with patch("MK3Live.connection.time.monotonic", side_effect=[1, 1.1, 1.5]):
            self.session.flush()
            self.session.flush()
            self.assertFalse(self.session.closed.is_set())
            self.session.flush()
            self.assertTrue(self.session.closed.is_set())

    def test_oversize_aborts_before_applying(self):
        self.peer.sendall(b"x" * 4096)
        self.tick()
        self.peer.sendall(b"x" * 4097)
        self.tick()
        self.tick()
        self.assertTrue(self.session.closed.is_set())
        self.assertTrue(self.session.commands.empty())

    def test_disconnect_is_observed_by_transport_in_same_tick(self):
        self.peer.close()
        self.tick()
        self.transport.tick.assert_called_once_with(self.session, None)
        self.assertTrue(self.session.closed.is_set())
