import sys
import unittest
from pathlib import Path
from types import SimpleNamespace as Obj

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "live"))

from MK3Live import devices  # noqa: E402


class Param:
    def __init__(self, value=1.0):
        self.value, self.min, self.max, self.is_enabled = value, 0.0, 1.0, True


class Song:
    def __init__(self, track=None):
        self.view = Obj(selected_track=track)
        self.steps = []

    def begin_undo_step(self):
        self.steps.append("begin")

    def end_undo_step(self):
        self.steps.append("end")


class Rack:
    can_have_chains = True

    def __init__(self, name="Bass Rack", count=0):
        self.name, self.variation_count, self.selected_variation_index = name, count, -1
        self.recalled, self.randomized = [], False

    def store_variation(self):
        self.variation_count += 1

    def recall_selected_variation(self):
        self.recalled.append(self.selected_variation_index)

    def randomize_macros(self):
        self.randomized = True


class DeviceTests(unittest.TestCase):
    def test_toggle_flips_device_on(self):
        device = Obj(name="Reverb", parameters=[Param(1.0)])
        self.assertEqual(devices.toggle(device), (True, "Reverb off"))
        self.assertEqual(device.parameters[0].value, 0.0)
        self.assertEqual(devices.toggle(device), (True, "Reverb on"))

    def test_delete_removes_from_parent_in_one_undo_step(self):
        deleted = []
        track = Obj(devices=[], delete_device=deleted.append)
        reverb = Obj(name="Reverb", canonical_parent=track)
        track.devices = [Obj(name="Synth"), reverb]
        song = Song()
        self.assertEqual(devices.delete(song, reverb), (True, "Deleted Reverb"))
        self.assertEqual(deleted, [1])
        self.assertEqual(song.steps, ["begin", "end"])

    def test_variations_store_then_cycle(self):
        rack = Rack()
        self.assertFalse(devices.variation(rack)[0])
        self.assertEqual(devices.variation(rack, store=True), (True, "Stored variation 1 · Bass Rack"))
        devices.variation(rack, store=True)
        self.assertEqual(devices.variation(rack), (True, "Variation 1 / 2 · Bass Rack"))
        self.assertEqual(devices.variation(rack), (True, "Variation 2 / 2 · Bass Rack"))
        self.assertEqual(devices.variation(rack), (True, "Variation 1 / 2 · Bass Rack"))
        self.assertEqual(rack.recalled, [0, 1, 0])

    def test_rack_found_around_device_or_on_track(self):
        rack = Rack()
        chain = Obj(canonical_parent=rack)
        inner = Obj(name="Operator", canonical_parent=chain)
        self.assertIs(devices.rack_for(Song(), inner), rack)
        track = Obj(devices=[Obj(name="EQ"), rack])
        self.assertIs(devices.rack_for(Song(track), Obj(name="EQ", canonical_parent=track)), rack)
        self.assertTrue(devices.randomize(rack)[0] and rack.randomized)


if __name__ == "__main__":
    unittest.main()
