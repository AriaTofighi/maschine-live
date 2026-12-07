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

    def test_record_arms_brace_layers_and_plays(self):
        song = Song(time=5.0)
        ok, message = arrangement.record(song, 2, True)
        self.assertTrue(ok and song.record_mode and song.arrangement_overdub and song.is_playing)
        self.assertEqual((song.loop_start, song.loop_length, song.current_song_time), (4.0, 8.0, 4.0))
        self.assertEqual(message, "Recording bars 2–3 · layering")
        self.assertEqual(arrangement.record(song, 2, True), (True, "Recording off · still playing"))
        self.assertFalse(song.record_mode)

    def test_take_wraps_inside_brace(self):
        song = Song(time=13.0, loop=True)
        song.loop_start, song.loop_length, song.record_mode = 4.0, 8.0, True
        self.assertEqual(arrangement.take(song), dict(state="recording", pos=1.0, length=8.0, bar=4.0))

    def test_edit_clip_and_duplicate(self):
        copies = []
        track = Obj(arrangement_clips=[], duplicate_clip_to_arrangement=lambda c, t: copies.append((c.name, t)))
        clip = Clip("Bass", 16.0, 24.0, track)
        track.arrangement_clips = [clip]
        song = Song(time=20.0)
        self.assertIs(arrangement.edit_clip(song, track), clip)
        self.assertEqual(arrangement.duplicate(song, clip), (True, "Copied Bass to bar 7"))
        self.assertEqual(copies, [("Bass", 24.0)])


if __name__ == "__main__":
    unittest.main()
