from types import SimpleNamespace as Obj
import unittest
from virtual_live import Parameter
from MK3Live.pages import Pages


def strip(index):
    volume = Parameter()
    volume.is_enabled = True
    volume.is_quantized = False
    return Obj(name="Track %d" % index, mixer_device=Obj(volume=volume, panning=volume, sends=[]),
               has_audio_output=True, output_meter_level=0.5, can_be_armed=True,
               mute=False, solo=False, arm=False)


class PageTests(unittest.TestCase):
    def setUp(self):
        self.rings = []
        self.pages = Pages(lambda *rect: self.rings.append(rect))
        self.tracks = [strip(i) for i in range(9)]
        self.song = Obj(visible_tracks=self.tracks, return_tracks=[], master_track=strip(10),
                        scenes=[object()], view=Obj(selected_track=self.tracks[0]))

    def command(self, action, **fields):
        return self.pages.apply(dict(dict(action="page." + action, generation=self.pages.generation), **fields), self.song)

    def test_mixer_banks_gestures_and_folds(self):
        self.command("mode", mode="Mixer")
        state = self.pages.snapshot(self.song)
        self.assertEqual(len(state["rows"]), 8)
        self.assertEqual(self.rings[-1], (0, 0, 8, 1, False))
        self.command("touch", index=0, gesture="g")
        fader = self.tracks[0].mixer_device.volume
        fader.value = 0.7
        self.command("nudge", index=0, gesture="g", delta=3)
        self.assertAlmostEqual(fader.value, 0.7 + 3/127)
        self.assertTrue(fader.touched)
        self.command("bank", delta=1)
        self.assertEqual(len(self.pages.snapshot(self.song)["rows"]), 1)
        self.assertFalse(fader.touched)
        self.assertFalse(self.command("nudge", index=0, delta=1, generation=state["generation"]))
        self.song.visible_tracks = self.tracks[:3]
        self.assertEqual(len(self.pages.snapshot(self.song)["rows"]), 3)
        self.command("push")
        self.pages.snapshot(self.song)
        self.assertEqual(self.rings[-1], (-1, -1, -1, -1, False))

    def test_device_quantized_steps_and_disabled_controls(self):
        parameter = self.tracks[0].mixer_device.volume
        parameter.name = "Mode"
        parameter.is_quantized = True
        parameter.min, parameter.max, parameter.value = 1, 3, 1
        device = Obj(name="Synth", parameters=[None, parameter], can_have_chains=False)
        self.tracks[0].devices = [device]
        self.tracks[0].view = Obj(selected_device=device)
        self.command("mode", mode="Device")
        self.assertEqual(self.pages.snapshot(self.song)["rows"][0]["label"], "Mode")
        self.command("nudge", index=0, delta=1, fine=True)
        self.assertEqual(parameter.value, 2)
        parameter.is_enabled = False
        self.assertFalse(self.command("nudge", index=0, delta=1))
