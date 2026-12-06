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

    def test_mixer_buttons_choose_layer_and_returns(self):
        self.command("mode", mode="Mixer")
        state = self.pages.snapshot(self.song)
        self.assertEqual(state["softLabels"][:4], ["Volume", "Pan", "Sends", "Returns"])
        self.assertEqual(state["softActive"], [0])
        self.assertTrue(self.command("soft", index=1, generation=state["generation"]))
        state = self.pages.snapshot(self.song)
        self.assertEqual((state["subtitle"], state["softActive"]), ("Pan", [1]))
        self.assertTrue(self.command("soft", index=3, generation=state["generation"]))
        state = self.pages.snapshot(self.song)
        self.assertEqual((state["title"], state["softActive"]), ("Returns", [1, 3]))
        self.assertFalse(self.command("soft", index=5, generation=state["generation"]))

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

    def test_session_corners_and_gate_release_across_bank_change(self):
        class Slot:
            def __init__(self, label):
                self.clip = Obj(name=label, is_playing=False, is_recording=False)
                self.has_clip = True
                self.is_triggered = False
                self.is_group_slot = False
                self.edges = []
            def set_fire_button_state(self, down):
                self.edges.append(down)
        self.song.scenes = [Obj(name=str(i)) for i in range(5)]
        for i, t in enumerate(self.tracks):
            t.clip_slots = [Slot("%d/%d" % (i, j)) for j in range(5)]
        self.command("mode", mode="Session")
        state = self.pages.snapshot(self.song)
        self.assertEqual(state["pads"][15], "3/3")
        self.command("padDown", index=15)
        self.command("bank", delta=1)
        self.pages.snapshot(self.song)
        self.command("axis", axis="horizontal", delta=1)
        self.pages.snapshot(self.song)
        self.command("axis", axis="vertical", delta=1)
        self.assertEqual(self.pages.snapshot(self.song)["pads"][15], "8/4")
        self.command("padUp", index=15, generation=state["generation"])
        self.assertEqual(self.tracks[3].clip_slots[3].edges, [True, False])
        self.assertEqual(self.rings[-1], (5, 1, 4, 4, False))

    def test_keys_pitch_order_and_octave_limits(self):
        self.command("mode", mode="Keys")
        pitches = self.pages.snapshot(self.song)["notes"]
        self.assertEqual(pitches[12], 36)
        self.assertEqual(pitches[3], 51)
        self.command("axis", axis="vertical", delta=2)
        self.assertEqual(self.pages.snapshot(self.song)["notes"][13], 38)
        self.command("bank", delta=9)
        self.assertIn(-1, self.pages.snapshot(self.song)["notes"])
