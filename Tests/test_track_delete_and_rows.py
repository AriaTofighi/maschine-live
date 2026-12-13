"""ERASE + GROUP A–H or SHIFT + ERASE deletes a track; the Arrangement shows 4, 6 or 8 track rows."""
import unittest
from types import SimpleNamespace as Obj
import virtual_live  # noqa: F401  (puts live/ on the path)
from MK3Live.controller import Transport
from MK3Live.arrange_page import ArrangePage


class FakeSong:
    def __init__(self, names):
        self.tracks = [Obj(name=n) for n in names]
        self.view = Obj(selected_track=self.tracks[0])
        self.events = []

    @property
    def visible_tracks(self):
        return list(self.tracks)

    def begin_undo_step(self):
        self.events.append("begin")

    def end_undo_step(self):
        self.events.append("end")

    def delete_track(self, index):
        self.events.append(("delete", index))
        del self.tracks[index]


class TrackDeleteTests(unittest.TestCase):
    def setUp(self):
        self.control = Transport()

    def test_deletes_the_group_buttons_track_in_one_undo_step(self):
        song = FakeSong(["1-Pigments", "2-MIDI", "3-Audio", "4-Audio"])
        self.assertTrue(self.control.apply(dict(action="track.delete", index=2), song))
        self.assertEqual([t.name for t in song.tracks], ["1-Pigments", "2-MIDI", "4-Audio"])
        self.assertEqual(song.events, ["begin", ("delete", 2), "end"])
        self.assertIn("Deleted 3-Audio", self.control.message)

    def test_follows_the_track_bank_and_ignores_empty_buttons(self):
        song = FakeSong(["T%d" % i for i in range(10)])
        self.control.track_offset = 8
        self.assertFalse(self.control.apply(dict(action="track.delete", index=4), song))
        self.assertTrue(self.control.apply(dict(action="track.delete", index=1), song))
        self.assertNotIn("T9", [t.name for t in song.tracks])

    def test_shift_erase_deletes_the_selected_track(self):
        song = FakeSong(["1 Drums", "2 Bass", "3 Keys"])
        song.view.selected_track = song.tracks[1]
        self.assertTrue(self.control.apply(dict(action="track.delete_selected"), song))
        self.assertEqual([t.name for t in song.tracks], ["1 Drums", "3 Keys"])
        self.assertEqual(song.events, ["begin", ("delete", 1), "end"])

    def test_shift_erase_leaves_returns_and_master_alone(self):
        song = FakeSong(["1 Drums", "2 Bass"])
        song.view.selected_track = Obj(name="A Reverb")
        self.assertFalse(self.control.apply(dict(action="track.delete_selected"), song))
        self.assertEqual(len(song.tracks), 2)

    def test_keeps_the_last_track(self):
        song = FakeSong(["Only"])
        self.assertFalse(self.control.apply(dict(action="track.delete", index=0), song))
        self.assertEqual(len(song.tracks), 1)


class ArrangeRowTests(unittest.TestCase):
    def test_d6_cycles_4_6_8_rows(self):
        page, song = ArrangePage(), FakeSong(["T%d" % i for i in range(10)])
        seen = []
        for _ in range(4):
            seen.append((page.rows, len(page.visible_tracks(song))))
            page.rows = page.row_counts[(page.row_counts.index(page.rows) + 1) % 3]
        self.assertEqual(seen, [(4, 4), (6, 6), (8, 8), (4, 4)])


if __name__ == "__main__":
    unittest.main()
