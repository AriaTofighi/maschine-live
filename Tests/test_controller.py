import unittest
import time
from virtual_live import Song, Transport, track
from MK3Live.connection import Session


class VolumeTests(unittest.TestCase):
    def setUp(self):
        self.song = Song()
        self.song.view.selected_track = track("Drums")
        self.control = Transport()
        self.session = Session("fake")
        self.tick()
        self.cid = 0

    def tick(self):
        self.control.tick(self.session, self.song)

    def command(self, action, cid=None, **fields):
        if cid is None:
            self.cid += 1
            cid = self.cid
        command = dict(id=cid, generation=self.control.generation, target="volume", gesture="touch")
        command.update(fields)
        self.session.commands.put((time.monotonic(), dict(command, action=action)))
        self.tick()

    def test_delta_resync_and_latest_meter(self):
        self.session = Session("incremental", incremental=True)
        self.tick()
        full = self.session.replies.get_nowait()
        self.assertEqual(full["kind"], "snapshot")
        self.command("transport.play")
        self.session.replies.get_nowait()  # ordered acknowledgement
        update = self.session.replies.get_nowait()
        self.assertEqual(update["base"], full["revision"])
        self.assertEqual(update["changes"], {"playing": True})
        self.session.resync.set()
        self.control.next_state = 0
        self.tick()
        self.assertTrue(self.session.replies.get_nowait()["playing"])
        self.session.put_meter(1, [0])
        self.session.put_meter(2, [7])
        self.assertEqual(self.session.take_meter()["levels"], [7])
        self.assertIsNone(self.session.take_meter())

    def test_rebase_retry_switch_and_timeout(self):
        old = self.song.view.selected_track.mixer_device.volume
        self.command("gesture.begin")
        self.assertTrue(old.touched)
        old.value = 0.7
        self.command("parameter.nudge", delta=3)
        self.command("parameter.nudge", cid=self.cid, delta=3)
        self.assertAlmostEqual(old.value, 0.7 + 3 / 127)
        generation = self.control.generation
        self.song.view.selected_track = track("Synth")
        self.command("parameter.nudge", generation=generation, delta=-4)
        self.assertFalse(old.touched)
        new = self.song.view.selected_track.mixer_device.volume
        self.assertEqual(new.value, 0.5)
        self.command("gesture.begin")
        self.control.touch_deadline = 0
        self.tick()
        self.assertFalse(new.touched)
        self.command("gesture.begin")
        self.session.closed.set()
        self.tick()
        self.assertFalse(new.touched)
