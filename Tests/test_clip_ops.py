from copy import copy
from types import SimpleNamespace as Obj
import unittest

import virtual_live  # make the Remote Script package importable
from MK3Live.clip_ops import resolve_edit_clip
from MK3Live.controller import Transport


class Clip:
    is_arrangement_clip = False
    is_midi_clip = True
    name = "Pattern"

    def __init__(self, song, loop_start=1.0, loop_end=5.0, length=None):
        self.song = song
        self.looping = True
        self.loop_start = loop_start
        self.loop_end = loop_end
        self.length = loop_end if length is None else length
        self.notes = []
        self.next_id = 1
        self.quantized = []
        self.automation = ["pan"]
        self.fail = False

    def note(self, pitch, start_time, **fields):
        defaults = dict(duration=0.25, velocity=90, probability=0.8, mute=False)
        note = Obj(pitch=pitch, start_time=start_time, note_id=self.next_id,
                   **dict(defaults, **fields))
        self.notes.append(note)
        self.next_id += 1
        return note.note_id

    def get_notes_extended(self, pitch, count, start, span):
        return [copy(n) for n in self.notes
                if pitch <= n.pitch < pitch + count and start <= n.start_time < start + span]

    def get_notes_by_id(self, ids):
        return [copy(n) for n in self.notes if n.note_id in ids]

    def apply_note_modifications(self, vector):
        self.song.mutation("modify")
        if self.fail:
            raise RuntimeError("injected")
        changed = {n.note_id: n for n in vector}
        self.notes[:] = [changed.get(n.note_id, n) for n in self.notes]

    def remove_notes_extended(self, pitch, count, start, span):
        self.song.mutation("remove")
        ids = {n.note_id for n in self.get_notes_extended(pitch, count, start, span)}
        self.notes[:] = [n for n in self.notes if n.note_id not in ids]

    def add_new_notes(self, specs):
        self.song.mutation("add")
        for spec in specs:
            self.note(**vars(spec))

    def clear_all_envelopes(self):
        self.song.mutation("automation")
        self.automation.clear()

    def quantize(self, grid, strength):
        self.song.mutation("quantize")
        self.quantized.append((grid, strength))


class Slot:
    def __init__(self, song, track):
        self.song = song
        self.canonical_parent = track
        self.clip = None

    @property
    def has_clip(self):
        return self.clip is not None

    def create_clip(self, length):
        self.song.mutation("create")
        assert self.clip is None
        self.clip = Clip(self.song, 0., length)


class Song:
    can_undo = can_redo = True
    loop = False
    current_song_time = 11.5
    root_note = 2

    def __init__(self):
        self.events = []
        self.undo_open = False
        self.scenes = [object()]
        self.view = Obj(selected_scene=self.scenes[0], detail_clip=None)
        self.track = Obj(has_midi_input=True, can_be_armed=True, is_frozen=False, arm=True,
                         current_monitoring_state=1, input_routing_type=Obj(display_name="MK3 Performance"),
                         input_routing_channel=Obj(display_name="All Channels"), arrangement_clips=[])
        self.track.clip_slots = [Slot(self, self.track)]
        self.track.duplicate_clip_to_arrangement = self.duplicate_clip_to_arrangement
        self.view.selected_track = self.track
        self.view.highlighted_clip_slot = self.track.clip_slots[0]
        self.tracks = [self.track]
        self.duplicates = []

    def begin_undo_step(self):
        assert not self.undo_open
        self.undo_open = True
        self.events.append("begin")

    def end_undo_step(self):
        assert self.undo_open
        self.undo_open = False
        self.events.append("end")

    def mutation(self, operation):
        assert self.undo_open
        self.events.append(operation)

    def undo(self):
        self.events.append("undo")

    def redo(self):
        self.events.append("redo")

    def duplicate_clip_to_arrangement(self, clip, beat):
        self.mutation("duplicate")
        self.duplicates.append((clip, beat))


class ClipShortcutTests(unittest.TestCase):
    def setUp(self):
        self.song = Song()
        self.slot = self.song.view.highlighted_clip_slot
        self.clip = self.slot.clip = Clip(self.song)
        self.arranger = False
        app = Obj(view=Obj(is_view_visible=lambda _: self.arranger))
        self.transport = Transport(application=lambda: app)
        self.transport.clip_ops.factory = Obj
        self.pages = self.transport.pages

    def command(self, action, *operations, ok=True, **fields):
        self.song.events.clear()
        self.assertEqual(self.transport.apply(dict(action=action, **fields), self.song), ok)
        expected = ["begin", *operations, "end"] if operations else []
        self.assertEqual(self.song.events, expected)
        self.assertFalse(self.song.undo_open)
        return self.transport.message

    def test_native_undo_and_redo_for_both_pairs(self):
        for action, method, message in (("undo", "undo", "Undo"), ("redo", "redo", "Redo"),
                                        ("step_undo", "undo", "Step undo"), ("step_redo", "redo", "Step redo")):
            with self.subTest(action=action):
                self.song.events.clear()
                self.assertTrue(self.transport.apply({"action": "edit." + action}, self.song))
                self.assertEqual(self.song.events, [method])
                self.assertEqual(self.transport.message, message)

    def test_quantize_shortcut_strengths_and_existing_configured_default(self):
        self.transport.looper.strength = 1
        self.command("clip.quantize", "quantize", amount=1.)
        self.command("clip.quantize", "quantize", amount=0.5)
        self.command("clip.quantize", "quantize")
        grid = self.transport.looper.grid_value()
        self.assertEqual(self.clip.quantized, [(grid, 1.), (grid, 0.5), (grid, 0.75)])

    def test_edit_target_prefers_highlighted_then_routed_slot_then_detail(self):
        detail = Clip(self.song)
        self.song.view.detail_clip = detail
        self.assertEqual(resolve_edit_clip(self.song, False, self.song.track), (self.slot, self.clip))
        empty = Slot(self.song, self.song.track)
        self.song.view.highlighted_clip_slot = empty
        self.assertEqual(resolve_edit_clip(self.song, False, self.song.track), (self.slot, self.clip))
        self.slot.clip = None
        self.assertEqual(resolve_edit_clip(self.song, False, self.song.track), (None, detail))

    def test_detail_and_duplicate_cannot_cross_views(self):
        self.song.view.detail_clip = self.clip
        self.clip.duplicate_loop = lambda: self.fail("Session loop changed from Arrangement")
        self.arranger = True
        self.assertIsNone(resolve_edit_clip(self.song, True, self.song.track)[1])
        self.assertIn("Arrangement clip", self.command("clip.duplicate", ok=False))
        self.slot.clip = None
        self.clip.is_arrangement_clip = True
        self.assertIsNone(resolve_edit_clip(self.song, False, self.song.track)[1])

    def test_nudge_wraps_in_both_directions_and_preserves_note_ids(self):
        note_id = self.clip.note(60, 1.0, expression="slide")
        self.command("clip.nudge", "modify", delta=-1)
        self.assertEqual(self.clip.notes[0].start_time, 4.9375)
        self.assertEqual(self.clip.notes[0].duration, 0.25)
        self.command("clip.nudge", "modify", delta=1)
        note = self.clip.notes[0]
        self.assertEqual((note.start_time, note.note_id, note.expression), (1., note_id, "slide"))
        self.assertEqual(note.duration, 0.25)

    def test_clip_nudge_preserves_notes_outside_loop(self):
        self.clip.length = 8.
        self.clip.note(60, 0.5)
        self.clip.note(61, 1.)
        self.clip.note(62, 5.)
        self.clip.note(63, 6.)
        self.command("clip.nudge", "modify", delta=1)
        self.assertEqual([n.start_time for n in self.clip.notes], [0.5, 1.0625, 5., 6.])

    def test_nudge_uses_unlooped_length_and_triplet_grid(self):
        self.clip.looping = False
        self.clip.length = 2.0
        self.clip.note(60, 0.)
        self.transport.looper.triplet = True
        self.command("clip.nudge", "modify", delta=-1)
        self.assertAlmostEqual(self.clip.notes[0].start_time, 2.0 - 1/24)

    def test_drum_nudge_prefers_focused_pad_and_falls_back_to_all_notes(self):
        self.clip.note(36, 2.)
        self.clip.note(38, 2.)
        self.clip.note(37, 0.5)
        pad = Obj(note=36, name="Kick")
        self.transport.drum_controls.binding = (self.song.track, Obj(view=Obj(selected_drum_pad=pad)))
        self.assertIn("Kick", self.command("clip.nudge", "modify", delta=1))
        self.assertEqual([n.start_time for n in self.clip.notes], [2.0625, 2., 0.5])
        pad.note = 37
        self.command("clip.nudge", "modify", delta=-1)
        self.assertEqual([n.start_time for n in self.clip.notes], [2., 1.9375, 0.5])

    def test_step_nudge_copy_and_transpose_target_only_selected_note(self):
        self.pages.mode = "Step"
        self.pages.steps.clip = self.clip
        self.pages.steps.note_id = self.clip.note(60, 2.0, velocity=70, mute=True)
        self.clip.note(60, 3.0)
        self.clip.note(64, 2.0)
        self.command("clip.nudge", "modify", delta=1)
        self.assertEqual([n.start_time for n in self.clip.notes], [2.0625, 3., 2.])
        self.command("clip.transpose", "modify", semitones=1)
        self.pages.steps.read(self.pages, self.song)
        self.assertEqual(self.pages.steps.pitch, 61)
        self.assertEqual(self.pages.steps.note_id, self.clip.notes[0].note_id)
        self.assertEqual([n.pitch for n in self.clip.notes], [61, 60, 64])
        self.assertIn("Copied 1 note", self.command("clip.copy"))
        self.command("clip.paste", "add")
        pasted = self.clip.notes[-1]
        self.assertEqual((pasted.pitch, pasted.start_time, pasted.velocity, pasted.mute), (61, 1., 70, True))

    def test_step_nudge_and_copy_ignore_selection_outside_changed_loop(self):
        self.pages.mode = "Step"
        self.pages.steps.clip = self.clip
        self.pages.steps.note_id = self.clip.note(60, 0.5)
        self.clip.note(62, 2.)
        self.command("clip.nudge", ok=False, delta=1)
        self.command("clip.copy", ok=False)
        self.assertEqual([n.start_time for n in self.clip.notes], [0.5, 2.])
        self.assertEqual(self.command("clip.paste", ok=False), "Nothing copied yet")

    def test_clear_step_lane_and_clear_all_keep_clip_loop_and_automation(self):
        self.pages.mode = "Step"
        self.pages.steps.pitch = 36
        self.clip.note(36, 0.5)
        self.clip.note(36, 1.)
        self.clip.note(36, 4.)
        self.clip.note(38, 2.)
        self.clip.note(127, 3.)
        self.command("clip.clear", "remove")
        self.assertEqual([n.pitch for n in self.clip.notes], [38, 127])
        self.pages.mode = "Drum"
        self.command("clip.clear", "remove")
        self.assertEqual(self.clip.notes, [])
        self.assertIs(self.slot.clip, self.clip)
        self.assertEqual((self.clip.loop_start, self.clip.loop_end, self.clip.length), (1., 5., 5.))
        self.assertEqual(self.clip.automation, ["pan"])

    def test_clear_automation_leaves_notes_intact(self):
        self.clip.note(60, 2.)
        self.command("clip.clear_auto", "automation")
        self.assertEqual(self.clip.automation, [])
        self.assertEqual(len(self.clip.notes), 1)

    def test_clear_automation_on_audio_clips(self):
        self.slot.clip = Obj(is_midi_clip=False, name="Audio Pattern", automation=["gain"])

        def clear_envelopes():
            self.song.mutation("automation")
            self.slot.clip.automation.clear()

        self.slot.clip.clear_all_envelopes = clear_envelopes
        self.assertEqual(self.command("clip.clear_auto", "automation"), "Cleared automation · Audio Pattern")
        self.assertEqual(self.slot.clip.automation, [])
        self.command("clip.clear", ok=False)

    def test_copy_paste_adds_notes_at_existing_clip_loop_start(self):
        self.clip.length = 8.
        self.clip.note(40, 0.5)
        self.clip.note(0, 1.5, velocity=45, probability=0.25, mute=True)
        self.clip.note(127, 4.)
        self.clip.note(42, 5.)
        self.clip.note(43, 6.)
        self.assertEqual(self.command("clip.copy"), "Copied 2 notes · Pattern")
        target = self.slot.clip = Clip(self.song, 3., 7.)
        existing = target.note(61, 3.)
        self.command("clip.paste", "add")
        self.assertEqual([(n.pitch, n.start_time) for n in target.notes], [(61, 3.), (0, 3.5), (127, 6.)])
        self.assertEqual(target.notes[0].note_id, existing)
        self.assertEqual((target.notes[1].velocity, target.notes[1].probability, target.notes[1].mute), (45, .25, True))

    def test_paste_creates_empty_session_slot_in_one_undo_step(self):
        self.clip.note(50, 2.)
        self.command("clip.copy")
        self.song.view.detail_clip = self.clip
        self.slot.clip = None
        self.song.track.is_frozen = True
        self.command("clip.paste", ok=False)
        self.assertIsNone(self.slot.clip)
        self.song.track.is_frozen = False
        self.song.view.selected_track = Obj(has_midi_input=False, clip_slots=[])
        self.command("clip.paste", "create", "add")
        self.assertEqual(self.slot.clip.length, 4.)
        self.assertEqual([(n.pitch, n.start_time) for n in self.slot.clip.notes], [(50, 1.)])

    def test_arrangement_paste_adds_to_active_clip_or_duplicates_at_playhead(self):
        self.arranger = True
        self.clip.is_arrangement_clip = True
        self.clip.start_time, self.clip.end_time = 0., 4.
        self.clip.note(48, 1.25)
        self.song.view.detail_clip = self.clip
        self.command("clip.copy")
        target = Clip(self.song, 0., 4.)
        target.start_time, target.end_time = 10., 14.
        self.song.view.detail_clip = None
        self.song.track.arrangement_clips = [self.clip, target]
        self.command("clip.paste", "add")
        self.assertEqual([(n.pitch, n.start_time) for n in target.notes], [(48, .25)])
        self.song.track.arrangement_clips = [self.clip]
        self.assertEqual(self.command("clip.paste", "duplicate"), "Pasted clip at bar 3")
        self.assertEqual(self.song.duplicates, [(self.clip, 11.5)])

    def test_paste_requires_a_copy(self):
        self.assertEqual(self.command("clip.paste", ok=False), "Nothing copied yet")

    def test_transpose_moves_all_pitches_and_rejects_partial_transpose(self):
        self.clip.note(12, 0.5)
        self.clip.note(115, 2.)
        for interval, expected in ((-12, [0, 103]), (-1, [0, 103]), (12, [12, 115]),
                                   (12, [24, 127]), (1, [24, 127]), (-1, [23, 126]), (1, [24, 127])):
            with self.subTest(interval=interval, expected=expected):
                permitted = all(0 <= n.pitch + interval <= 127 for n in self.clip.notes)
                if permitted:
                    self.command("clip.transpose", "modify", semitones=interval)
                else:
                    self.assertEqual(self.command("clip.transpose", ok=False, semitones=interval), "At pitch limit")
                self.assertEqual([n.pitch for n in self.clip.notes], expected)

    def test_transpose_falls_back_to_playing_layout_without_midi_clip(self):
        self.slot.clip = None
        for mode in ("Keys", "Chords"):
            with self.subTest(mode=mode):
                self.pages.mode = "Arrange"
                self.pages.pad_mode = mode
                self.assertEqual(self.command("clip.transpose", semitones=-1), "Root C♯")
                self.assertEqual(self.song.root_note, 1)
                self.assertEqual(self.command("clip.transpose", semitones=1), "Root D")
                self.assertEqual(self.song.root_note, 2)
                self.assertEqual(self.command("clip.transpose", semitones=12), "Octave 4" if mode == "Keys" else "Octave 2")
                self.assertEqual(self.command("clip.transpose", semitones=-12), "Octave 3" if mode == "Keys" else "Octave 1")

    def test_failed_note_edit_still_closes_undo_step(self):
        self.clip.note(60, 2.)
        self.clip.fail = True
        with self.assertRaisesRegex(RuntimeError, "injected"):
            self.transport.apply({"action": "clip.nudge", "delta": 1}, self.song)
        self.assertEqual(self.song.events, ["begin", "modify", "end"])
        self.assertFalse(self.song.undo_open)


if __name__ == "__main__":
    unittest.main()
