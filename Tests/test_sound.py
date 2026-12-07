"""The knobs follow the sound on Drum, Keys and Chords, and the Perform strip follows the last knob."""
import time
import unittest
from types import SimpleNamespace as Obj

from unittest.mock import patch
from virtual_live import Parameter
from MK3Live.pages import Pages
from MK3Live.sound import Sound


def param(name, value=0.5):
    p = Parameter()
    p.name = p.original_name = name
    p.value = value
    p.is_enabled = True
    p.is_quantized = False
    return p


def device(name, cls, *names, **fields):
    base = dict(can_have_chains=False, can_have_drum_pads=False, type=1)
    base.update(fields)
    return Obj(name=name, class_name=cls, parameters=[param("Device On", 1)] + [param(n) for n in names], **base)


class SoundTests(unittest.TestCase):
    def setUp(self):
        self.simpler = device("Kick", "OriginalSimpler", *["P%d" % i for i in range(10)])
        pad = Obj(name="Kick", note=36, chains=[Obj(devices=[self.simpler])])
        empty = Obj(name="", note=37, chains=[])
        self.rack = device("808 Kit", "DrumGroupDevice", "Macro 1", "Macro 2", visible_macro_count=2,
                           can_have_drum_pads=True, chains=[], visible_drum_pads=[pad, empty] + [empty] * 14)
        self.rack.can_have_chains = True
        self.rack.view = Obj(selected_drum_pad=pad)
        self.pad, self.empty = pad, empty
        arp = device("Arp", "MidiArpeggiator", "Rate", type=4)
        self.synth = device("Drift", "Drift", "Osc 1 Wave", "LP Freq")
        self.drums = Obj(name="Drums", devices=[self.rack])
        self.keys = Obj(name="Keys", devices=[arp, self.synth])
        self.song = Obj(tracks=[], view=Obj(selected_track=self.drums))
        self.sound = Sound()

    def test_drum_knobs_follow_the_focused_pad_or_the_kit(self):
        self.assertEqual(self.sound.target(self.song, "Drum")[1:], (self.simpler, "Kick"))
        self.rack.view.selected_drum_pad = self.empty
        self.assertEqual(self.sound.target(self.song, "Drum")[1:], (self.rack, "Kit"))
        self.rack.view.selected_drum_pad = self.pad
        self.sound.apply(dict(action="sound.kit"), self.song, "Drum")
        self.assertEqual(self.sound.target(self.song, "Drum")[1:], (self.rack, "Kit"))

    def test_keys_knobs_skip_midi_effects_to_the_instrument(self):
        self.song.view.selected_track = self.keys
        self.assertIs(self.sound.target(self.song, "Keys")[1], self.synth)

    def test_gestures_banks_and_generation(self):
        state = self.sound.snapshot(self.song, "Drum", lambda p: "%.2f" % p.value)
        self.assertEqual(state["title"], "Kick")
        self.assertEqual(state["rows"][0]["label"], "P0")
        self.assertEqual(state["banks"], ["Bank 1", "Bank 2"])
        gen = state["generation"]
        first = self.simpler.parameters[1]
        self.assertTrue(self.sound.apply(dict(action="sound.touch", index=0, gesture="g", generation=gen), self.song, "Drum"))
        self.assertTrue(self.sound.apply(dict(action="sound.nudge", index=0, gesture="g", delta=10, generation=gen),
                                         self.song, "Drum"))
        self.assertTrue(first.touched)
        self.assertAlmostEqual(first.value, 0.5 + 10 / 127)
        self.assertTrue(self.sound.apply(dict(action="sound.release", index=0, gesture="g", generation=gen), self.song, "Drum"))
        self.assertFalse(first.touched)
        self.assertTrue(self.sound.apply(dict(action="sound.bank", delta=1, generation=gen), self.song, "Drum"))
        state = self.sound.snapshot(self.song, "Drum", lambda p: "")
        self.assertEqual(state["rows"][0]["label"], "P8")
        self.assertNotEqual(state["generation"], gen)
        self.assertFalse(self.sound.apply(dict(action="sound.nudge", index=0, delta=1, generation=gen), self.song, "Drum"),
                         "a turn aimed at the previous bank doesn't land on the new one")

    def test_perform_strip_follows_the_last_knob_on_any_page(self):
        pages = Pages()
        page_param = param("Cutoff")
        pages.last_param = (page_param, time.monotonic() - 1)
        self.assertIs(pages.touched_param(), page_param)
        sound_param = param("Decay")
        pages.sound.last_param = (sound_param, time.monotonic())
        self.assertIs(pages.touched_param(), sound_param)
        sound_param.is_enabled = False
        self.assertIs(pages.touched_param(), page_param)

    def test_sound_caches_banks_and_publishes_track(self):
        with patch("MK3Live.sound.device_banks", return_value=[("Main", [self.simpler.parameters[1]])]) as resolve:
            for _ in range(3):
                state = self.sound.snapshot(self.song, "Drum", lambda p: "%.2f" % p.value)
            self.assertEqual(resolve.call_count, 1)
            self.assertEqual(state["track"], "Drums")
            self.sound.reset()
            self.assertIsNone(self.sound.binding)
            self.assertIsNone(self.sound.last_param)
            self.sound.snapshot(self.song, "Drum", lambda p: "%.2f" % p.value)
            self.assertEqual(resolve.call_count, 2)


if __name__ == "__main__":
    unittest.main()
