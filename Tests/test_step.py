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

    def test_held_step_edits_and_locks_use_hid_order(self):
        for i in (12,13,14):
            self.assertTrue(self.cmd("padDown",index=i,velocity=70))
        self.assertTrue(self.cmd("nudge",index=4,delta=20,held=[14,12]))
        self.assertEqual([n.velocity for n in self.clip.notes],[70,70,90])
        self.assertTrue(self.cmd("nudge",index=0,delta=8,held=[14,12]))
        self.assertEqual([n.velocity for n in self.clip.notes],[78,70,98])
        writes = []
        self.pages.last_param = (Obj(name="Pan",min=-1,max=1,is_enabled=True),1)
        self.clip.automation_envelope = lambda p:Obj(insert_step=lambda *a:writes.append(a))
        self.assertTrue(self.cmd("nudge",index=7,delta=25,held=[14,12]))
        self.assertEqual(writes,[(1.5,0.25,0.5),(2,0.25,0.5)])

    def test_fill_keeps_existing_hits_and_stays_in_loop(self):
        for i in (12,15):
            self.assertTrue(self.cmd("padDown",index=i,velocity=77))
        self.assertTrue(self.cmd("soft",index=5,held=[15,12]))
        self.assertEqual(sorted((n.start_time,n.velocity) for n in self.clip.notes),
                         [(1.5,77),(1.75,100),(2,100),(2.25,77)])
        self.assertTrue(self.cmd("soft",index=5,held=[15,12]))
        self.assertEqual(len(self.clip.notes),4)

    def test_create_arrangement_clip_from_empty_step_page(self):
        made = []
        self.track.name = "Kit"
        self.track.arrangement_clips = []
        self.track.create_midi_clip = lambda start, length: made.append((start, length))
        self.song.is_playing = False
        self.song.current_song_time = 7.5
        self.song.loop = False
        self.pages.arranger = True
        frame = self.pages.snapshot(self.song)
        self.assertEqual(frame["footer"], "Create a pattern at bar 3")
        self.assertTrue(self.cmd("soft", index=2))
        self.assertEqual(made, [(6, 12)])

    def test_create_arrangement_clip_while_playing_anchors_to_loop_without_seeking(self):
        made = []
        self.track.name = "Kit"
        self.track.arrangement_clips = []
        self.track.create_midi_clip = lambda start, length: made.append((start, length))
        self.song.is_playing = True
        self.song.current_song_time = 2.0
        self.song.loop = True
        self.song.loop_start = 12.0
        self.pages.arranger = True
        frame = self.pages.snapshot(self.song)
        self.assertEqual(frame["footer"], "Create a pattern at bar 5")
        self.assertTrue(self.cmd("soft", index=1))
        self.assertEqual(made, [(12.0, 6.0)])
        self.assertEqual(self.song.current_song_time, 2.0)

    def arranger_track(self):
        self.track.name = "Kit"
        self.track.arrangement_clips = []
        self.song.is_playing = False
        self.song.current_song_time = 7.5
        self.song.loop = False
        self.song.view.detail_clip = None
        self.pages.arranger = True

    def test_new_arrangement_clip_is_selected_and_a_blocked_one_says_why(self):
        self.arranger_track()
        created = Obj(start_time=6., end_time=9., is_midi_clip=True)
        self.track.create_midi_clip = lambda start, length: created
        self.assertTrue(self.cmd("soft", index=0))
        self.assertIs(self.song.view.detail_clip, created)
        self.track.arrangement_clips = [Obj(start_time=8., end_time=12.)]
        self.song.view.detail_clip = None
        self.pages.notice = None
        self.assertFalse(self.cmd("soft", index=1))
        self.assertIn("in the way", self.pages.notice)

    def test_page_left_on_an_arrangement_clip_never_creates_a_session_clip(self):
        self.arranger_track()
        self.slot.has_clip = False
        self.slot.create_clip = lambda length: self.fail("created a Session clip")
        self.track.arrangement_clips = [Obj(start_time=6., end_time=12., is_midi_clip=True, is_arrangement_clip=True,
                                            looping=True, loop_start=0., loop_end=6., length=6., notes=[],
                                            get_notes_extended=lambda *a: [], playing_position=0.)]
        self.track.create_midi_clip = lambda *a: self.fail("created an Arrangement clip")
        self.pages.steps.page = 1
        self.assertTrue(self.cmd("soft", index=0))
        self.assertEqual(self.pages.steps.page, 0)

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
