import unittest
from test_arrangement import Song, Obj, Clip, arrangement
from MK3Live.pages import Pages


class SongPadTests(unittest.TestCase):
    def setUp(self):
        self.song = song = Song(loop=True)
        self.copies = []
        song.scenes = [object(), object()]
        song.loop_length = 32
        song.tracks = [self.track("Drums", 8), self.track("Bass", 32)]
        song.visible_tracks = song.tracks[:1]
        song.view.selected_track = song.tracks[0]
        self.pages = Pages()

    def track(self, name, size):
        clip = Obj(name=name, color=123, length=size, is_playing=False, looping=True)
        return Obj(
            name=name,
            arrangement_clips=[],
            playing_slot_index=0,
            clip_slots=[Obj(has_clip=True, clip=clip), Obj(has_clip=False)],
            duplicate_clip_to_arrangement=lambda c, t: self.copies.append((c.name, t)),
        )

    def open(self, kind):
        self.assertTrue(self.pages.apply(dict(action="page.mode", mode="Session", workspace=kind), self.song))
        return self.pages.snapshot(self.song)

    def press(self, index, action="soft", **kwargs):
        return self.pages.apply(
            dict(action="page." + action, generation=self.pages.generation, index=index, **kwargs), self.song
        )

    def test_shift_session_scene_button_stamps_the_visible_scene(self):
        self.pages.launcher.bind(self.pages, self.song)
        command = dict(action="page.soft", index=0, fine=True, generation=self.pages.generation)
        self.assertTrue(self.pages.launcher.apply(self.pages, self.song, command))
        self.assertEqual(self.copies, [("Drums", i) for i in (0, 8, 16, 24)] + [("Bass", 0)])

    def test_stamps_hidden_tracks_and_repeats_short_loops(self):
        self.assertTrue(arrangement.stamp_scene(self.song, 0)[0])
        self.assertEqual(self.copies, [("Drums", i) for i in (0, 8, 16, 24)] + [("Bass", 0)])
        self.assertEqual(self.song.loop_start, 32)

    def test_empty_explicit_scene_never_falls_back(self):
        self.assertFalse(arrangement.stamp_scene(self.song, 1)[0])
        self.assertFalse(self.copies)

    def test_preflight_before_any_write(self):
        bass = self.song.tracks[1]
        bass.arrangement_clips = [Clip("Existing", 31, 34)]
        self.assertFalse(arrangement.stamp_scene(self.song, 0)[0])
        bass.arrangement_clips = []
        bass.clip_slots[0].clip.length = 12
        self.assertFalse(arrangement.stamp_scene(self.song, 0)[0])
        self.assertFalse(self.copies)

    def test_partial_failure_keeps_cursor_and_closes_undo(self):
        steps = []
        self.song.begin_undo_step = lambda: steps.append("begin")
        self.song.end_undo_step = lambda: steps.append("end")

        def refuse(*args):
            raise RuntimeError()

        self.song.tracks[1].duplicate_clip_to_arrangement = refuse
        ok, msg = arrangement.stamp_scene(self.song, 0)
        self.assertFalse(ok)
        self.assertIn("Undo", msg)
        self.assertEqual(steps, ["begin", "end"])
        self.assertEqual(self.song.loop_start, 0)

    def test_boundary_refused(self):
        self.song.loop_start = 32
        for start, end in [(0, 64), (60, 72), (64, 68)]:
            self.song.tracks[0].arrangement_clips = [Clip("Test", start, end)]
            self.assertFalse(arrangement.duplicate_section(self.song)[0])
        self.assertFalse(self.copies)

    def test_focus_loop_rename_and_jump(self):
        jumps = []
        cue = Obj(name="First", time=4, jump=lambda: jumps.append(4))
        self.song.cue_points = [Obj(name="Next", time=20), cue]
        self.assertEqual(self.open("Sections")["pads"][0], "2 · First")
        self.assertTrue(self.press(0, "padDown", select=True))
        self.assertFalse(jumps)
        self.assertTrue(self.press(1))
        self.assertEqual((self.song.loop_start, self.song.loop_length), (4, 16))
        self.assertTrue(self.press(7))
        self.assertEqual(cue.name, "Intro")
        self.assertTrue(self.press(0, "padDown"))
        self.assertEqual(jumps, [4])

    def test_pattern_only_and_stale_track(self):
        self.assertEqual(self.open("Patterns")["workspace"], "Patterns")
        self.assertTrue(self.press(0, "padDown"))
        self.assertTrue(self.press(6))
        self.assertEqual(len(self.copies), 4)
        self.song.view.selected_track = self.song.tracks[1]
        self.assertFalse(self.press(6))
        self.assertEqual(len(self.copies), 4)

    def test_record_session_performance_independent_of_desktop_view(self):
        from MK3Live.controller import Transport

        transport = Transport()
        self.assertTrue(transport.apply(dict(action="page.mode", mode="Session"), self.song))
        playing = self.song.is_playing
        for expected in (True, False):
            self.assertTrue(transport.apply(dict(action="transport.perform"), self.song))
            self.assertEqual(self.song.record_mode, expected)
            self.assertEqual(self.song.is_playing, playing, "SHIFT + REC arms Arrangement Record; PLAY starts it")

    def test_pattern_length_and_layering(self):
        self.open("Patterns")
        self.assertTrue(self.press(0, "padDown"))
        self.assertTrue(self.press(5))
        self.assertTrue(self.press(6))
        self.assertEqual(len(self.copies), 8)
        self.assertEqual((self.song.loop_start, self.song.loop_length), (0, 64))

    def test_stopped_erase_only_removes_locator(self):
        self.song.cue_points = [Obj(name="Drop", time=20)]
        self.song.is_cue_point_selected = lambda: self.song.current_song_time == 20
        self.song.set_or_delete_cue = self.song.cue_points.clear
        self.open("Sections")
        self.song.is_playing = True
        self.assertFalse(self.press(0, "padDown", erase=True))
        self.song.is_playing = False
        self.assertTrue(self.press(0, "padDown", erase=True))
        self.assertEqual(self.song.cue_points, [])
