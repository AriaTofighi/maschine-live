import unittest
from types import ModuleType, SimpleNamespace as Obj
import virtual_live
from MK3Live import api_inventory, arrangement, track_move
from MK3Live.controller import Transport
from MK3Live.pages import Pages


class Track:
    is_part_of_selection = is_foldable = is_grouped = False
    name = "Bass"
    devices = ()
    view = Obj(selected_device=None)
    arrangement_clips = ()


class ControlTests(unittest.TestCase):
    def setUp(self):
        tracks = [Track() for _ in range(4)]
        self.track = tracks[1]
        self.track.is_part_of_selection = True
        self.song = Obj(tracks=tracks, visible_tracks=tracks, return_tracks=[], master_track=Track(),
                        view=Obj(selected_track=self.track, detail_clip=None), loop=False,
                        record_mode=False, session_record=False, current_song_time=0., is_playing=False,
                        session_automation_record=False, signature_numerator=4, signature_denominator=4)

    def test_play_resumes_at_the_playhead_and_restart_explicitly_rewinds(self):
        control = Transport()
        song = self.song
        song.start_time, song.current_song_time = 0., 13.75
        song.loop, song.loop_start = True, 8.
        starts = []

        def resume():
            starts.append(song.current_song_time)
            song.is_playing = True

        song.continue_playing = resume
        song.start_playing = lambda: self.fail("PLAY and RESTART must not jump to the insert marker")
        song.stop_playing = lambda: setattr(song, "is_playing", False)
        self.assertTrue(control.apply(dict(action="transport.play"), song))
        self.assertTrue(control.apply(dict(action="transport.play"), song))
        self.assertEqual(starts, [13.75])
        song.current_song_time = 15.5
        self.assertTrue(control.apply(dict(action="transport.stop"), song))
        self.assertTrue(control.apply(dict(action="transport.play"), song))
        self.assertEqual(starts, [13.75, 15.5])
        self.assertTrue(control.apply(dict(action="transport.stop"), song))
        self.assertTrue(control.apply(dict(action="transport.restart"), song))
        self.assertEqual(starts, [13.75, 15.5, 8.])
        song.loop = False
        self.assertTrue(control.apply(dict(action="transport.restart"), song))
        self.assertEqual(song.current_song_time, 0.)
        self.assertEqual(len(starts), 3)

    def test_play_does_not_retrigger_a_count_in(self):
        self.song.is_counting_in = True
        self.song.continue_playing = lambda: self.fail("already counting in")
        self.assertTrue(Transport().apply(dict(action="transport.play"), self.song))

    def test_stop_while_counting_in_before_playback(self):
        calls = []
        self.song.is_counting_in = True
        self.song.stop_playing = lambda: calls.append("stop")
        self.assertTrue(Transport().apply(dict(action="transport.stop"), self.song))
        self.assertEqual(calls, ["stop"])

    def test_identity_and_single_selection(self):
        expected = track_move.prepare(self.song, 1, 1)
        self.assertFalse(track_move.verified(self.song, expected))
        self.song.tracks[1:3] = reversed(self.song.tracks[1:3])
        self.assertTrue(track_move.verified(self.song, expected))
        self.song.master_track.is_part_of_selection = True
        with self.assertRaises(ValueError):
            track_move.prepare(self.song, 2, -1)

    def test_refuses_group_playback_bad_index_and_boundary(self):
        for arg in [(1, 0), (0, -1), (2, 1), (True, 1), (1, True)]:
            with self.assertRaises(ValueError):
                track_move.prepare(self.song, *arg)
        self.track.is_grouped = True
        with self.assertRaises(ValueError):
            track_move.prepare(self.song, 1, 1)
        self.track.is_grouped = False
        self.song.is_playing = True
        with self.assertRaises(ValueError):
            track_move.prepare(self.song, 1, 1)

    def test_move_verification_is_one_shot(self):
        control = Transport(application=lambda: Obj(view=Obj(is_view_visible=lambda name: True)))
        control.pages.mode = "Arrange"
        control.pages.arrange.displayed_track = self.track
        cmd = dict(action="track.move_prepare", generation=control.pages.generation, index=1, delta=1, token="test")
        self.assertFalse(control.apply(dict(cmd, generation=-1), self.song))
        self.assertTrue(control.apply(cmd, self.song))
        self.song.tracks[1:3] = reversed(self.song.tracks[1:3])
        verify = dict(action="track.move_verify", token="test")
        self.assertTrue(control.apply(verify, self.song))
        self.assertFalse(control.apply(verify, self.song))

    def test_copy_to_playhead_preserves_offsets_and_preflights(self):
        copies = []
        self.song.loop, self.song.loop_start, self.song.loop_length = True, 16., 8.
        self.song.current_song_time = 2.
        self.track.arrangement_clips = [Obj(start_time=17., end_time=20.)]
        self.track.duplicate_clip_to_arrangement = lambda c, pos: copies.append(pos)
        self.song.tracks[-1].arrangement_clips = [Obj(start_time=3., end_time=5.)]
        self.assertFalse(arrangement.duplicate_section(self.song, at_playhead=True)[0])
        self.assertFalse(copies)
        self.song.tracks[-1].arrangement_clips = []
        self.song.is_playing = True
        self.assertFalse(arrangement.duplicate_section(self.song, at_playhead=True)[0])
        self.song.is_playing = False
        self.assertTrue(arrangement.duplicate_section(self.song, at_playhead=True)[0])
        self.assertEqual(copies, [3.])
        self.assertEqual(self.song.loop_start, 2.)

    def automation(self):
        self.log = []
        self.param = Obj(name="Pan", min=-1., max=1., value=0., is_enabled=True,
                         canonical_parent=Obj(canonical_parent=self.track),
                         begin_gesture=lambda: self.log.append("begin"), end_gesture=lambda: self.log.append("end"))
        self.pages = Pages()
        self.pages.arranger = True
        self.pages.last_param = (self.param, 1)
        self.pages.apply(dict(action="page.mode", mode="Channel", workspace="Automation"), self.song)
        state = self.pages.snapshot(self.song)
        return dict(action="page.soft", generation=state["generation"], index=0, fine=True)

    def test_pass_needs_arm_and_record_and_ends_gesture(self):
        cmd = self.automation()
        self.assertFalse(self.pages.apply(cmd, self.song))
        self.song.is_playing = self.song.session_automation_record = self.song.record_mode = True
        self.assertFalse(self.pages.apply(dict(cmd, fine=False), self.song))
        self.assertTrue(self.pages.apply(cmd, self.song))
        self.assertEqual(self.param.value, -1.)
        for position in (.25, .5, .75, .97, 1.):
            self.song.current_song_time = position
            self.pages.studio.tick(self.song)
        self.assertEqual(self.param.value, 1.)
        self.assertEqual(self.log, ["begin", "end"])
        self.assertTrue(self.song.session_automation_record)

    def test_pass_ends_on_track_change_and_disconnect(self):
        cmd = self.automation()
        self.song.is_playing = self.song.session_automation_record = self.song.record_mode = True
        self.assertTrue(self.pages.apply(cmd, self.song))
        self.song.view.selected_track = Track()
        self.pages.studio.tick(self.song)
        self.assertEqual(self.log, ["begin", "end"])
        self.song.view.selected_track = self.track
        self.assertTrue(self.pages.apply(cmd, self.song))
        self.pages.close()
        self.assertEqual(self.log, ["begin", "end"] * 2)

    def test_inventory_does_not_read_properties(self):
        class Song:
            class View:
                @property
                def selected_track(self):
                    raise AssertionError("No property reads")
        module = ModuleType("Song")
        module.Song = Song
        result = api_inventory.inventory(Obj(Song=module), "12")
        self.assertFalse(result["classes"]["Song.Song.View"]["selected_track"]["setter"])
