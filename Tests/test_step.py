from types import SimpleNamespace as Obj
import unittest
import virtual_live  # make the Remote Script package importable
from MK3Live.pages import Pages
from MK3Live.step import Steps


class Clip:
    is_midi_clip = looping = is_playing = True
    loop_start = 1.5
    loop_end = 4.5
    playing_position = 2
    fail = False

    def __init__(self):
        self.notes = []
    def get_notes_extended(self, pitch, count, start, span):
        return [n for n in self.notes if n.pitch == pitch and start <= n.start_time < start + span]
    def add_new_notes(self, notes):
        for n in notes:
            n.note_id = len(self.notes) + 10
            n.probability = 1
            self.notes.append(n)
    def get_notes_by_id(self, ids):
        return [n for n in self.notes if n.note_id in ids]
    def apply_note_modifications(self, vector):
        if self.fail:
            raise RuntimeError("injected")
    def remove_notes_by_id(self, ids):
        self.notes[:] = [n for n in self.notes if n.note_id not in ids]


class StepTests(unittest.TestCase):
    def setUp(self):
        self.clip = Clip()
        self.slot = Obj(clip=self.clip, has_clip=True)
        self.track = Obj(has_midi_input=True, is_frozen=False, clip_slots=[self.slot])
        self.groups = []
        self.song = Obj(view=Obj(highlighted_clip_slot=self.slot, selected_track=self.track),
                        signature_numerator=3, signature_denominator=4, tempo=128, is_playing=True,
                        begin_undo_step=lambda: self.groups.append(1), end_undo_step=lambda: self.groups.append(-1))
        self.pages = Pages()
        self.pages.steps = Steps(Obj)
        self.pages.mode = "Step"

    def cmd(self, action, **fields):
        frame = self.pages.snapshot(self.song)
        return self.pages.apply(dict(action="page."+action, generation=frame["generation"], **fields), self.song)

    def test_stacked_notes_and_balanced_failed_edit(self):
        self.cmd("padDown", index=12)
        self.assertEqual(self.clip.notes[0].start_time, 1.5)
        self.clip.add_new_notes([Obj(pitch=36, start_time=1.57, duration=0.25, velocity=89, expression="keep")])
        self.cmd("padDown", index=12)
        self.cmd("nudge", index=0, delta=2)
        self.assertEqual(self.clip.notes[1].velocity, 91)
        self.assertEqual(self.clip.notes[1].expression, "keep")
        self.clip.fail = True
        with self.assertRaises(RuntimeError):
            self.cmd("nudge", index=2, delta=-12)
        self.assertEqual(sum(self.groups), 0)
        self.cmd("padDown", index=12, erase=True)
        self.assertEqual(len(self.clip.notes), 1)
        self.assertEqual(self.clip.notes[0].velocity, 100)

    def test_grid_edges_frozen_and_replaced_clip(self):
        for i, width in enumerate(self.pages.steps.durations):
            self.pages.steps.grid = i
            self.cmd("padDown", index=13)
            self.assertTrue(any(abs(n.start_time - 1.5 - width) < 1e-8 for n in self.clip.notes))
            self.clip.notes.clear()
        self.pages.steps.grid = 1
        self.assertFalse(self.cmd("padDown", index=3))
        old = self.pages.snapshot(self.song)["generation"]
        self.slot.clip = Clip()
        self.assertFalse(self.pages.apply(dict(action="page.padDown", generation=old, index=12), self.song))
        self.track.is_frozen = True
        self.assertFalse(self.cmd("padDown", index=12))

    def test_step_uses_pad_velocity_with_clamping(self):
        self.cmd("padDown", index=12, velocity=47)
        self.assertEqual(self.clip.notes[0].velocity, 47)
        self.cmd("padDown", index=13, velocity=200)
        self.assertEqual(self.clip.notes[1].velocity, 127)
        self.cmd("padDown", index=14, velocity="bad")
        self.assertEqual(self.clip.notes[2].velocity, 100)
