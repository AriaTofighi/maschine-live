import sys
import unittest
from pathlib import Path
from types import SimpleNamespace as Obj

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "live"))

from MK3Live import arrangement  # noqa: E402


class Song:
    def __init__(self, time=0.0, loop=False, playing=False):
        self.signature_numerator, self.signature_denominator = 4, 4
        self.current_song_time, self.loop, self.is_playing = time, loop, playing
        self.loop_start, self.loop_length = 0.0, 16.0
        self.record_mode, self.arrangement_overdub = False, False
        self.view = Obj(detail_clip=None, selected_track=None)

    def start_playing(self):
        self.is_playing = True


class Clip:
    is_arrangement_clip = True

    def __init__(self, name, start, end, track=None):
        self.name, self.start_time, self.end_time, self.canonical_parent = name, start, end, track


class ArrangementTests(unittest.TestCase):
    def test_length_sets_brace_at_playhead_bar(self):
        song = Song(time=33.5)
        self.assertEqual(arrangement.length(song, 4), (True, "Loop 4 bars · bars 9–12"))
        self.assertEqual((song.loop, song.loop_start, song.loop_length), (True, 32.0, 16.0))
        self.assertEqual(arrangement.length(song, 1), (True, "Loop 1 bar · bar 9"))

    def test_next_section_moves_brace(self):
        song = Song(loop=True)
        song.loop_start, song.loop_length = 32.0, 8.0
        self.assertEqual(arrangement.next_section(song, 2), (True, "Next section · bars 11–12"))
        self.assertEqual(song.current_song_time, 40.0)

    def test_record_preserves_custom_loop_and_linear_mode(self):
        # Custom 12-bar loop set with knobs must NOT snap back to rigid `bars=8` on REC!
        song = Song(time=5.0, loop=True)
        song.loop_start, song.loop_length = 0.0, 48.0  # 12 bars
        ok, message = arrangement.record(song, 8, True)
        self.assertTrue(ok and song.record_mode and song.arrangement_overdub and song.is_playing)
        self.assertEqual((song.loop, song.loop_start, song.loop_length, song.current_song_time), (True, 0.0, 48.0, 0.0))
        self.assertEqual(message, "Recording bars 1–12 · layering")
        self.assertEqual(arrangement.record(song, 8, True), (True, "Recording off · still playing"))
        self.assertFalse(song.record_mode)

        # When Loop is off, REC records linearly without turning Loop back on.
        linear = Song(time=8.0, loop=False)
        linear.loop_start, linear.loop_length = 0.0, 32.0
        ok, message = arrangement.record(linear, 4, True)
        self.assertTrue(ok and linear.record_mode and linear.is_playing)
        self.assertFalse(linear.loop)
        self.assertEqual((linear.loop_length, linear.current_song_time), (32.0, 8.0))
        self.assertEqual(message, "Recording bar 3")

        # Stopped with record_mode already armed still starts recording instead of saying "still playing".
        armed_stopped = Song(time=4.0, loop=True, playing=False)
        armed_stopped.record_mode = True
        armed_stopped.loop_start, armed_stopped.loop_length = 4.0, 16.0
        ok, message = arrangement.record(armed_stopped, 2, True)
        self.assertTrue(ok and armed_stopped.record_mode and armed_stopped.is_playing)
        self.assertEqual(armed_stopped.loop_length, 16.0)

    def test_take_wraps_inside_brace(self):
        song = Song(time=13.0, loop=True, playing=True)
        song.loop_start, song.loop_length, song.record_mode = 4.0, 8.0, True
        self.assertEqual(arrangement.take(song), dict(state="recording", pos=1.0, length=8.0, bar=4.0))
        song.is_playing = False
        self.assertIsNone(arrangement.take(song), "stopped record-armed state shouldn't poll take progress")

    def test_edit_clip_ignores_stale_detail_clip_from_other_track(self):
        track_a = Obj(arrangement_clips=[])
        track_b = Obj(arrangement_clips=[])
        clip_a = Clip("Track A Clip", 0.0, 16.0, track_a)
        clip_b = Clip("Track B Clip", 0.0, 16.0, track_b)
        track_a.arrangement_clips = [clip_a]
        song = Song(time=4.0)
        song.view.detail_clip = clip_a
        song.view.selected_track = track_b
        # Track B has no clip yet: stale detail_clip from Track A must NOT be returned!
        self.assertIsNone(arrangement.edit_clip(song, track_b))
        # Once Track B has a clip under the playhead, return Track B's clip.
        track_b.arrangement_clips = [clip_b]
        self.assertIs(arrangement.edit_clip(song, track_b), clip_b)
        # On Track A, detail_clip is returned as expected.
        song.view.selected_track = track_a
        self.assertIs(arrangement.edit_clip(song, track_a), clip_a)

    def test_at_playhead_keeps_custom_loop_length_when_loop_was_off(self):
        song = Song(time=17.0, loop=False)
        song.loop_length = 48.0  # 12 bars
        ok, msg = arrangement.at_playhead(song, bars=4)
        self.assertTrue(ok and song.loop)
        self.assertEqual((song.loop_start, song.loop_length), (16.0, 48.0))
        self.assertEqual(msg, "Loop at playhead · bars 5–16")

    def test_edit_clip_and_duplicate(self):
        copies = []
        track = Obj(arrangement_clips=[], duplicate_clip_to_arrangement=lambda c, t: copies.append((c.name, t)))
        clip = Clip("Bass", 16.0, 24.0, track)
        track.arrangement_clips = [clip]
        song = Song(time=20.0)
        self.assertIs(arrangement.edit_clip(song, track), clip)
        self.assertEqual(arrangement.duplicate(song, clip), (True, "Copied Bass to bar 7"))
        self.assertEqual(copies, [("Bass", 24.0)])

    def test_to_bar_one_at_playhead_shift_and_manual_edges(self):
        song = Song(time=36.0, loop=True)
        song.loop_start, song.loop_length = 32.0, 16.0  # bars 9-12
        self.assertEqual(arrangement.to_bar_one(song), (True, "Loop at bar 1 · bars 1–4"))
        self.assertEqual((song.loop_start, song.loop_length, song.current_song_time), (0.0, 16.0, 0.0))

        song.current_song_time = 21.0  # bar 6
        self.assertEqual(arrangement.at_playhead(song), (True, "Loop at playhead · bars 6–9"))
        self.assertEqual((song.loop_start, song.loop_length), (20.0, 16.0))

        self.assertEqual(arrangement.shift_section(song, -1), (True, "Previous section · bars 2–5"))
        self.assertEqual(song.loop_start, 4.0)
        self.assertEqual(arrangement.shift_section(song, -1), (True, "Previous section · bars 1–4"))
        self.assertEqual(song.loop_start, 0.0)

        # Slide whole brace forward by 2 bars, then shrink left edge by 1 bar (right edge stays at beat 24).
        self.assertEqual(arrangement.move_brace(song, 2), (True, "Loop bars 3–6"))
        self.assertEqual((song.loop_start, song.loop_length), (8.0, 16.0))
        self.assertEqual(arrangement.move_start(song, 1), (True, "Loop start · bars 4–6"))
        self.assertEqual((song.loop_start, song.loop_length), (12.0, 12.0))
        # Extend right edge by 2 bars (left edge stays at beat 12).
        self.assertEqual(arrangement.move_end(song, 2), (True, "Loop end · bars 4–8"))
        self.assertEqual((song.loop_start, song.loop_length), (12.0, 20.0))
        # Fine beat scrub on playhead.
        song.current_song_time = 4.0
        self.assertEqual(arrangement.scrub_playhead(song, 2, fine=True), (True, "Playhead · bar 2"))
        self.assertEqual(song.current_song_time, 6.0)

    def test_duplicate_section_and_delete_clip(self):
        copies = []
        deleted = []
        t1 = Obj(arrangement_clips=[], duplicate_clip_to_arrangement=lambda c, t: copies.append(("t1", c.name, t)),
                 delete_clip=lambda c: deleted.append(c.name))
        t2 = Obj(arrangement_clips=[], duplicate_clip_to_arrangement=lambda c, t: copies.append(("t2", c.name, t)))
        c1 = Clip("Drums", 0.0, 8.0, t1)
        c2 = Clip("Bass", 4.0, 8.0, t2)
        c_outside = Clip("Outro", 16.0, 24.0, t1)
        t1.arrangement_clips = [c1, c_outside]
        t2.arrangement_clips = [c2]
        song = Song(time=2.0, loop=True)
        song.tracks = [t1, t2]
        song.loop_start, song.loop_length = 0.0, 8.0
        ok, msg = arrangement.duplicate_section(song)
        self.assertTrue(ok)
        self.assertEqual(copies, [("t1", "Drums", 8.0), ("t2", "Bass", 12.0)])
        self.assertEqual(song.loop_start, 8.0)
        self.assertIn("2 clips", msg)

        song.current_song_time = 2.0
        ok, msg = arrangement.delete_clip(song, t1)
        self.assertTrue(ok)
        self.assertEqual(deleted, ["Drums"])
        self.assertEqual(msg, "Deleted Drums")

    def test_step_reads_arrangement_midi_clip(self):
        from MK3Live.pages import Pages
        note = Obj(note_id=1, pitch=36, start_time=0.0, duration=0.25, velocity=110, probability=1.0)
        clip = Obj(name="Beat", is_arrangement_clip=True, is_midi_clip=True, looping=False,
                   length=4.0, start_time=0.0, end_time=4.0, is_playing=False, playing_position=0.0,
                   get_notes_extended=lambda p, s, st, sp: [note] if p == 36 else [])
        t1 = Obj(name="Drums", arrangement_clips=[clip], has_midi_input=True, is_frozen=False, clip_slots=[])
        song = Song(time=1.0, loop=True)
        song.tempo = 120.0
        song.view = Obj(detail_clip=clip, selected_track=t1, highlighted_clip_slot=None)
        pages = Pages()
        pages.mode = "Step"
        pages.arranger = True
        pages.route_track = t1
        snap = pages.snapshot(song)
        self.assertEqual(snap["mode"], "Step")
        self.assertEqual(snap["lights"][12], "clip")  # step 0 is HID bottom-left (index 12)

    def test_create_clip_fit_loop_punch_and_retry_take(self):
        from virtual_live import Transport
        made = []
        track = Obj(name="Keys", has_midi_input=True, is_frozen=False, arrangement_clips=[])

        def creator(start, length):
            c = Clip("Keys", start, start + length, track)
            c.is_midi_clip = True
            track.arrangement_clips.append(c)
            made.append((start, length))
            return c

        track.create_midi_clip = creator
        song = Song(time=9.0, loop=True, playing=False)
        song.loop_start, song.loop_length = 8.0, 16.0
        song.punch_in = song.punch_out = False
        song.can_undo = True
        song.events = []
        song.undo = lambda: song.events.append("undo")
        song.stop_playing = lambda: (setattr(song, "is_playing", False), song.events.append("stop"))
        song.view.selected_track = track

        ok, msg = arrangement.create_clip(song, track, bars=2)
        self.assertTrue(ok)
        self.assertEqual(made, [(8.0, 16.0)])
        self.assertIn("4-bar clip", msg)
        self.assertFalse(arrangement.create_clip(song, track, bars=2)[0])

        song.loop_start, song.loop_length, song.loop = 0.0, 4.0, False
        self.assertTrue(arrangement.fit_loop_to_clip(song, track.arrangement_clips[0])[0])
        self.assertEqual((song.loop, song.loop_start, song.loop_length), (True, 8.0, 16.0))

        self.assertEqual(arrangement.toggle_punch(song), (True, "Punch in/out · bars 3–6"))
        self.assertTrue(song.punch_in and song.punch_out)
        ok, msg = arrangement.record(song, 2, True)
        self.assertTrue(ok and song.is_playing and song.record_mode)
        self.assertEqual(song.current_song_time, 4.0)  # 1-bar pre-roll before bar 3 (beat 8)
        self.assertIn("punch", msg)

        ok, msg = arrangement.retry_take(song, True)
        self.assertTrue(ok and song.is_playing and song.record_mode)
        self.assertEqual(song.events, ["stop", "undo"])
        self.assertEqual(song.current_song_time, 4.0)

        app = Obj(view=Obj(is_view_visible=lambda name: name == "Arranger"))
        t = Transport(application=lambda: app)
        song.re_enable_automation_enabled = True
        song.re_enable_automation = lambda: song.events.append("re_enable")
        self.assertTrue(t.apply(dict(action="transport.auto_arm"), song))
        self.assertEqual(song.events[-1], "re_enable")

    def test_cues_stamp_scene_and_track_duplicate_audio(self):
        from virtual_live import Transport, Parameter
        t1 = Obj(name="Drums", color=0x112233, mute=False, solo=False, arm=True, has_midi_input=True,
                 can_be_armed=True, is_frozen=False, devices=[], arrangement_clips=[], clip_slots=[],
                 mixer_device=Obj(volume=Parameter()))
        clip = Clip("Beat", 0.0, 8.0, t1)
        clip.length = 8.0
        t1.clip_slots = [Obj(has_clip=True, clip=clip)]
        stamped = []
        t1.duplicate_clip_to_arrangement = lambda c, pos: stamped.append((c.name, pos))
        song = Song(time=0.0, loop=True, playing=False)
        song.loop_start, song.loop_length = 16.0, 8.0
        song.back_to_arranger = True
        song.tracks = song.visible_tracks = [t1]
        song.scenes = [object()]
        song.view = Obj(selected_track=t1, selected_scene=song.scenes[0], detail_clip=None,
                        highlighted_clip_slot=None, follow_song=False)
        song.cue_points = [Obj(time=0.0, name="Intro"), Obj(time=16.0, name="Chorus")]
        song.set_or_delete_cue = lambda: song.cue_points.append(Obj(time=8.0, name="Verse"))
        self.assertTrue(arrangement.set_cue(song)[0])
        self.assertEqual(arrangement.jump_cue(song, 1), (True, "Verse · bar 3"))
        self.assertEqual(song.current_song_time, 8.0)

        ok, msg = arrangement.stamp_scene(song)
        self.assertTrue(ok)
        self.assertEqual(stamped, [("Beat", 16.0)])
        self.assertFalse(song.back_to_arranger)
        self.assertEqual((song.loop_start, song.loop_length), (24.0, 8.0))
        self.assertIn("Stamped 1 clip", msg)

        duped = []
        created_audio = []
        song.begin_undo_step = lambda: None
        song.end_undo_step = lambda: None
        song.duplicate_track = lambda idx: duped.append(idx)
        song.create_audio_track = lambda idx: (created_audio.append(idx), Obj(name="Audio 2"))[1]
        app = Obj(view=Obj(is_view_visible=lambda name: name == "Arranger"))
        t = Transport(application=lambda: app)
        self.assertTrue(t.apply(dict(action="track.duplicate", index=0), song))
        self.assertEqual(duped, [0])
        self.assertTrue(t.apply(dict(action="track.new_audio"), song))
        self.assertEqual(created_audio, [-1])


if __name__ == "__main__":
    unittest.main()
