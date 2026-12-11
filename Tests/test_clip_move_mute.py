"""Arrange page clip editing: move by bars, clip on/off, target stepping and binding."""
import time
import unittest
from types import SimpleNamespace as Obj

from virtual_live import Transport
from MK3Live import arrangement
from MK3Live.pages import Pages


class Clip:
    is_midi_clip = True
    is_arrangement_clip = True
    is_recording = False
    color = 0xFF4422

    def __init__(self, name, start, end, muted=False):
        self.name, self.start_time, self.end_time, self.muted = name, float(start), float(end), muted

    def __repr__(self):
        return "Clip(%s, %g, %g)" % (self.name, self.start_time, self.end_time)


class Track:
    def __init__(self, song, *clips):
        self.song = song
        self.name, self.color, self.mute, self.solo, self.arm = "Kit", 0xFF8844, False, False, True
        self.has_midi_input = self.can_be_armed = True
        self.is_frozen = False
        self.devices = []
        self.arrangement_clips = list(clips)
        self.fail_on_copy = None

    returns_copy = False
    snap = 0.

    def duplicate_clip_to_arrangement(self, clip, position):
        self.song.mutation("copy %g" % position)
        if self.fail_on_copy == len([e for e in self.song.events if e.startswith("copy")]):
            raise RuntimeError("Live refused")
        at = position + self.snap
        made = Clip(clip.name, at, at + clip.end_time - clip.start_time, clip.muted)
        self.arrangement_clips.append(made)
        return made if self.returns_copy else None

    def delete_clip(self, clip):
        self.song.mutation("delete %g" % clip.start_time)
        self.arrangement_clips.remove(clip)


class Song:
    signature_numerator = signature_denominator = 4
    loop = False
    loop_start = 0.
    loop_length = 16.
    tempo = 120.
    record_mode = False
    is_playing = False

    def __init__(self, *clips):
        self.events = []
        self.undo_open = False
        self.current_song_time = 0.
        self.track = Track(self, *clips)
        self.tracks = self.visible_tracks = [self.track]
        self.view = Obj(selected_track=self.track, detail_clip=None, follow_song=False,
                        highlighted_clip_slot=None, selected_scene=None)

    def begin_undo_step(self):
        self.undo_open = True
        self.events.append("begin")

    def end_undo_step(self):
        self.undo_open = False
        self.events.append("end")

    def mutation(self, operation):
        assert self.undo_open
        self.events.append(operation)

    def undo(self):
        self.events.append("undo")

    def stop_playing(self):
        # Live returns the playhead to where playback started.
        self.is_playing = False
        self.current_song_time = 0.


def spans(track):
    return sorted((c.start_time, c.end_time) for c in track.arrangement_clips)


class MoveClipTests(unittest.TestCase):
    def test_move_clear_of_the_source(self):
        clip = Clip("Verse", 0, 4)
        song = Song(clip)
        ok, message = arrangement.move_clip(song, clip, 2)
        self.assertTrue(ok)
        self.assertEqual(spans(song.track), [(8, 12)])
        self.assertEqual(song.events, ["begin", "copy 8", "delete 0", "end"])
        self.assertEqual(song.view.detail_clip.start_time, 8)
        self.assertEqual(message, "Moved Verse · bar 3")

    def test_overlapping_move_stages_clear_of_both_ranges(self):
        clip = Clip("Verse", 0, 8)
        other = Clip("Outro", 16, 20)
        song = Song(clip, other)
        ok, _ = arrangement.move_clip(song, clip, 1)
        self.assertTrue(ok)
        self.assertEqual(spans(song.track), [(4, 12), (16, 20)])
        # Staged one bar past the last clip, then copied home and removed.
        self.assertEqual(song.events, ["begin", "copy 24", "delete 0", "copy 4", "delete 24", "end"])

    def test_refuses_before_bar_one_and_onto_another_clip(self):
        clip = Clip("Verse", 4, 8)
        song = Song(clip, Clip("Chorus", 12, 16))
        self.assertEqual(arrangement.move_clip(song, clip, -2), (False, "Move would cross bar 1"))
        self.assertEqual(arrangement.move_clip(song, clip, 2), (False, "Destination occupied"))
        self.assertEqual(song.events, [])

    def test_abutting_clips_with_float_drift_are_not_occupied(self):
        clip = Clip("Verse", 0, 4)
        song = Song(clip, Clip("Chorus", 8 - 1e-9, 12))
        ok, _ = arrangement.move_clip(song, clip, 1)
        self.assertTrue(ok)
        self.assertEqual(spans(song.track), [(4, 8), (8 - 1e-9, 12)])

    def test_failure_after_a_change_is_undone(self):
        clip = Clip("Verse", 0, 8)
        song = Song(clip)
        song.track.fail_on_copy = 2
        ok, message = arrangement.move_clip(song, clip, 1)
        self.assertFalse(ok)
        self.assertEqual(message, "Live couldn't move this clip")
        self.assertEqual(song.events[-2:], ["end", "undo"])

    def test_failure_before_any_change_is_not_undone(self):
        clip = Clip("Verse", 0, 4)
        song = Song(clip)
        song.track.duplicate_clip_to_arrangement = lambda *_: (_ for _ in ()).throw(RuntimeError("no"))
        self.assertFalse(arrangement.move_clip(song, clip, 1)[0])
        self.assertNotIn("undo", song.events)


    def test_copy_snapped_to_an_audio_sample_is_still_found(self):
        clip = Clip("Loop", 0, 4)
        song = Song(clip)
        song.track.snap = 2.3e-5
        self.assertTrue(arrangement.move_clip(song, clip, 1)[0])
        self.assertAlmostEqual(song.view.detail_clip.start_time, 4 + 2.3e-5)

    def test_returned_copy_is_used_and_float_drift_at_bar_one_is_clamped(self):
        clip = Clip("Verse", 4 - 1e-9, 8)
        song = Song(clip)
        song.track.returns_copy = True
        ok, _ = arrangement.move_clip(song, clip, -1)
        self.assertTrue(ok)
        self.assertEqual(song.view.detail_clip.start_time, 0.)

    def test_a_failed_detail_view_focus_keeps_the_move(self):
        clip = Clip("Verse", 0, 4)
        song = Song(clip)

        class View:
            selected_track = song.track

            @property
            def detail_clip(self):
                return None

            @detail_clip.setter
            def detail_clip(self, value):
                raise RuntimeError("focus refused")
        song.view = View()
        ok, _ = arrangement.move_clip(song, clip, 2)
        self.assertTrue(ok)
        self.assertNotIn("undo", song.events)
        self.assertEqual(spans(song.track), [(8, 12)])

    def test_tracks_without_arrangement_clips_are_refused(self):
        song = Song()
        song.view.selected_track = Obj(name="Master")
        self.assertFalse(arrangement.move_clip(song, Clip("X", 0, 4), 1)[0])


class ClipCommandTests(unittest.TestCase):
    def setUp(self):
        self.clip = Clip("Verse", 0, 4)
        self.song = Song(self.clip, Clip("Chorus", 8, 12))
        self.song.view.detail_clip = self.clip
        self.arranger = True
        app = Obj(view=Obj(is_view_visible=lambda _: self.arranger))
        self.transport = Transport(application=lambda: app)
        self.transport.pages.mode = "Arrange"

    def command(self, action, **fields):
        fields.setdefault("generation", self.transport.pages.generation)
        self.transport.message = None
        ok = self.transport.apply(dict(action=action, **fields), self.song)
        return ok, self.transport.message

    def test_mute_toggles_the_target_named_by_the_host(self):
        self.assertEqual(self.command("clip.mute", start=0, end=4), (True, "Off · Verse · bar 1"))
        self.assertTrue(self.clip.muted)
        self.assertEqual(self.command("clip.mute", start=0, end=4), (True, "On · Verse · bar 1"))
        self.assertFalse(self.clip.muted)

    def test_stale_or_missing_target_is_refused(self):
        self.assertEqual(self.command("clip.mute", start=8, end=12), (False, "Select an Arrangement clip"))
        self.assertEqual(self.command("clip.mute"), (False, "Select an Arrangement clip"))
        self.assertEqual(self.command("clip.move", delta=1, start=8, end=12), (False, "Select an Arrangement clip"))
        self.assertFalse(self.clip.muted)
        self.assertEqual(spans(self.song.track), [(0, 4), (8, 12)])

    def test_recording_clip_and_session_view_are_refused_with_a_message(self):
        self.clip.is_recording = True
        self.assertEqual(self.command("clip.mute", start=0, end=4), (False, "Finish recording before editing the clip"))
        self.clip.is_recording = False
        self.arranger = False
        ok, message = self.command("clip.move", delta=1, start=0, end=4)
        self.assertFalse(ok)
        self.assertIn("Arrangement View", message)

    def test_move_keeps_the_view_when_the_clip_stays_visible(self):
        self.transport.pages.arrange.view_start = 0.
        ok, message = self.command("clip.move", delta=1, start=0, end=4)
        self.assertTrue(ok, message)
        self.assertEqual(spans(self.song.track), [(4, 8), (8, 12)])
        self.assertEqual(self.transport.pages.arrange.view_start, 0.)

    def test_quick_second_move_naming_the_old_range_is_accepted(self):
        self.assertTrue(self.command("clip.move", delta=1, start=0, end=4)[0])
        # The host hasn't seen the moved clip yet, so it names the old range again.
        ok, message = self.command("clip.move", delta=-1, start=0, end=4)
        self.assertTrue(ok, message)
        self.assertEqual(spans(self.song.track), [(0, 4), (8, 12)])

    def test_stop_during_count_in_leaves_the_selection(self):
        self.song.is_playing = self.song.record_mode = True
        self.song.is_counting_in = True
        self.song.current_song_time = 2.
        self.assertTrue(self.transport.apply(dict(action="transport.stop"), self.song))
        self.assertIs(self.song.view.detail_clip, self.clip)

    def test_stop_on_a_loop_wrap_selects_the_take(self):
        take = Clip("Take", 16, 24)
        self.song.track.arrangement_clips.append(take)
        self.song.view.detail_clip = None
        self.song.is_playing = self.song.record_mode = True
        self.song.current_song_time = 16.
        self.assertTrue(self.transport.apply(dict(action="transport.stop"), self.song))
        self.assertIs(self.song.view.detail_clip, take)

    def test_stop_selects_the_take_from_where_recording_ended(self):
        take = Clip("Take", 16, 24)
        self.song.track.arrangement_clips.append(take)
        self.song.view.detail_clip = None
        self.song.is_playing = self.song.record_mode = True
        self.song.current_song_time = 24.
        self.assertTrue(self.transport.apply(dict(action="transport.stop"), self.song))
        self.assertIs(self.song.view.detail_clip, take)


class ArrangeTargetTests(unittest.TestCase):
    def setUp(self):
        self.first, self.second = Clip("A", 0, 4), Clip("B", 16, 20)
        self.song = Song(self.first, self.second)
        self.pages = Pages()
        self.pages.mode = "Arrange"
        self.page = self.pages.arrange

    def snapshot(self):
        return self.page.snapshot(self.pages, self.song)["arrange"]

    def tilt(self, delta):
        return self.page.apply(self.pages, self.song, dict(action="page.axis", axis="horizontal", tilt=True,
                                                            delta=delta, generation=self.pages.generation))

    def test_playhead_crossing_clips_keeps_the_page_generation(self):
        self.song.is_playing = True
        self.snapshot()
        generation = self.pages.generation
        for t in (1., 10., 17.):
            self.song.current_song_time = t
            self.snapshot()
        self.assertEqual(self.pages.generation, generation)

    def test_playhead_fallback_does_not_scroll_the_view(self):
        self.page.view_start = 32.
        self.song.is_playing = True
        self.song.current_song_time = 17.
        state = self.snapshot()
        self.assertEqual(state["viewStart"], 32.)
        self.assertIn("B", state["targetLabel"])

    def test_target_range_is_sent_when_scrolled_out_of_view(self):
        self.song.view.detail_clip = self.second
        self.snapshot()
        self.page.view_start = 64.
        state = self.snapshot()
        self.assertEqual((state["targetStart"], state["targetEnd"]), (16, 20))
        self.assertEqual(state["tracks"][0]["clips"], [])

    def test_a_deleted_track_in_the_remembered_target_does_not_break_the_page(self):
        class Deleted:
            def __eq__(self, other):
                raise RuntimeError("Object no longer exists")
            __hash__ = object.__hash__
        self.page.last_target_range = (Deleted(), 0., 4.)
        self.song.view.detail_clip = self.second
        self.page.view_start = 64.
        self.assertEqual(self.snapshot()["viewStart"], 16.)

    def test_stepping_to_a_distant_clip_turns_follow_off(self):
        self.page.view_bars = 4
        self.song.view.follow_song = True
        self.song.is_playing = True
        self.song.current_song_time = 1.
        self.snapshot()
        self.assertTrue(self.tilt(1))
        self.assertFalse(self.song.view.follow_song)
        self.assertEqual(self.snapshot()["viewStart"], 16.)

    def test_stepping_without_a_selection_starts_from_the_playhead(self):
        self.song.current_song_time = 10.
        self.assertTrue(self.tilt(1))
        self.assertIs(self.song.view.detail_clip, self.second)
        self.song.view.detail_clip = None
        self.assertTrue(self.tilt(-1))
        self.assertIs(self.song.view.detail_clip, self.first)


class UnconfirmedLoadTests(unittest.TestCase):
    def test_device_replaced_in_place_counts_as_loaded_and_checks_are_throttled(self):
        from MK3Live.browser import Places

        class Replaced:
            name = "Pigments"
            chains = ()

            def __eq__(self, other):
                raise RuntimeError("Object no longer exists")
            __hash__ = object.__hash__

        places = Places()
        track = Obj(name="Lead", devices=(Replaced(),))
        places.unconfirmed_load = dict(track=track, label="Pad", name="Lead", count=1, prints=[("Analog", ())],
                                       deadline=time.monotonic() + 2, next_check=time.monotonic() + 60)
        self.assertFalse(places.tick_pending_load(None))
        places.unconfirmed_load["next_check"] = 0
        self.assertTrue(places.tick_pending_load(None))
        self.assertEqual(places.status, "Loaded Pad → Lead")


if __name__ == "__main__":
    unittest.main()
