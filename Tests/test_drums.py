import unittest
from types import SimpleNamespace as Obj
from virtual_live import Song
from MK3Live.drums import DrumControls


class Slot:
    has_clip = False
    is_triggered = False
    fires = 0

    def fire(self):
        self.fires += 1


class DrumTests(unittest.TestCase):
    def setUp(self):
        self.rack = Obj(can_have_drum_pads=True, visible_drum_pads=[
            Obj(note=n, name=str(n), mute=False, solo=False, chains=[Obj(color=12)])
            for n in range(52, 68)], view=Obj(selected_drum_pad=None, drum_pads_scroll_position=13))
        self.slot = Slot()
        self.track = Obj(name="Drums", has_midi_input=True, can_be_armed=True, arm=True,
                         input_routing_type=Obj(display_name="MK3 Performance"),
                         input_routing_channel=Obj(display_name="All Channels"),
                         current_monitoring_state=1, devices=[self.rack], color=0,
                         clip_slots=[self.slot, Slot()], is_frozen=False)
        self.song = Song()
        self.song.scenes = [object(), object()]
        self.song.view = Obj(selected_track=Obj(name="Synth"), selected_scene=self.song.scenes[0])
        self.song.tracks = [self.track]
        self.control = DrumControls()

    def test_armed_target_and_revalidated_record(self):
        state = self.control.snapshot(self.song)
        self.assertEqual(state["target"], "Drums")
        self.assertEqual(state["pads"][0]["note"], 52)
        command = dict(generation=state["generation"], action="drum.record.start")
        self.assertTrue(self.control.apply(command, self.song))
        self.song.view.selected_scene = self.song.scenes[1]
        self.assertFalse(self.control.apply(command, self.song))
        self.assertEqual(self.track.clip_slots[1].fires, 0)
        self.song.view.selected_scene = self.song.scenes[0]
        self.slot.has_clip = True
        self.slot.clip = Obj(is_recording=False)
        self.assertFalse(self.control.snapshot(self.song)["record"])
        self.assertEqual(self.slot.fires, 1)

    def test_manual_reference_preserves_arming(self):
        self.track.arm = False
        self.song.view.selected_track = self.track
        available = self.control.snapshot(self.song)
        self.assertTrue(available["canReference"])
        self.assertTrue(self.control.apply(dict(action="drum.reference", generation=available["generation"]), self.song))
        layout = self.control.snapshot(self.song)
        self.assertEqual(layout["layoutTrack"], "Drums")
        self.assertEqual(layout["target"], "")
        self.assertFalse(layout["record"])
        self.assertEqual(len(layout["pads"]), 16)
        self.assertFalse(self.track.arm)

    def test_encoder_steps_the_selected_pad_within_the_shown_16(self):
        gen = self.control.snapshot(self.song)["generation"]
        step = lambda d: self.control.apply(dict(generation=gen, action="drum.step", delta=d), self.song)
        self.assertTrue(step(1))
        self.assertEqual(self.rack.view.selected_drum_pad.note, 52)
        self.assertTrue(step(3))
        self.assertEqual(self.rack.view.selected_drum_pad.note, 55)
        self.assertTrue(step(-40))
        self.assertEqual(self.rack.view.selected_drum_pad.note, 52)
        self.assertTrue(step(40))
        self.assertEqual(self.rack.view.selected_drum_pad.note, 67)

    def test_routing_and_banks(self):
        self.song.tracks.append(Obj(**vars(self.track)))
        self.assertFalse(self.control.snapshot(self.song)["pads"])
        self.song.tracks[1].arm = False
        self.song.tracks[1].current_monitoring_state = 0
        state = self.control.snapshot(self.song)
        self.assertIn("Monitor In", state["status"])
        self.assertTrue(self.control.apply(dict(generation=state["generation"], action="drum.bank", delta=1), self.song))
        self.assertEqual(self.rack.view.drum_pads_scroll_position, 17)
        self.track.input_routing_channel = Obj(display_name="Ch. 3")
        self.assertFalse(self.control.snapshot(self.song)["target"])
