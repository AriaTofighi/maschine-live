import json
from pathlib import Path
import runpy
from types import SimpleNamespace
import unittest

import virtual_live  # Adds live/ to the module path.
from MK3Live.banks import param_norm
from MK3Live.instruments import PIGMENTS_NKS_SLOT_INDEX, SUPPORTED
from MK3Live.browser import Places
from MK3Live.clip_ops import scene_slot
from MK3Live.interop import owner_track, undo_step
from MK3Live.pages import Pages
from MK3Live.native_synths import SynthControl

ROOT = Path(__file__).resolve().parents[1]


class EditorSupportTests(unittest.TestCase):
    def test_undo_requires_both_methods_and_closes_on_failure(self):
        events = []
        song = SimpleNamespace(begin_undo_step=lambda: events.append("begin"))
        with undo_step(song) as grouped:
            self.assertFalse(grouped)
        self.assertEqual(events, [])
        song.end_undo_step = lambda: events.append("end")
        with self.assertRaises(RuntimeError), undo_step(song) as grouped:
            self.assertTrue(grouped)
            raise RuntimeError("deleted")
        self.assertEqual(events, ["begin", "end"])

    def test_stale_scene_and_owner_do_not_block_later_valid_matches(self):
        class Stale:
            def __eq__(self, other):
                raise RuntimeError("invalidated")

            @property
            def canonical_parent(self):
                raise RuntimeError("invalidated")

        stale, valid = Stale(), object()
        song = SimpleNamespace(tracks=[stale, valid], scenes=[stale, valid], view=SimpleNamespace(selected_scene=valid))
        track = SimpleNamespace(clip_slots=[1, 2])
        self.assertEqual(scene_slot(song, track), 2)
        self.assertIs(owner_track(SimpleNamespace(canonical_parent=valid), song), valid)
        song.view.selected_scene = Stale()
        self.assertIsNone(scene_slot(song, track))
        deleted = Stale()
        self.assertIsNone(owner_track(deleted, song))
        app = SimpleNamespace(view=SimpleNamespace(toggle_browse=lambda: None))
        places = Places(application=lambda: app)
        self.assertFalse(places._exit_hotswap(SimpleNamespace(hotswap_target=deleted), song, valid))

    def test_disconnect_forgets_section_selection_and_notice(self):
        pages = Pages()
        pages.song_pads.open("Sections")
        pages.song_pads.selected = object()
        pages.notice = "From the previous set"
        pages.disconnect()
        self.assertIsNone(pages.song_pads.selected)
        self.assertEqual(pages.song_pads.kind, "")
        self.assertIsNone(pages.notice)

    def test_deleted_parameter_returns_zero(self):
        class Deleted:
            @property
            def min(self):
                raise RuntimeError("deleted")

        self.assertEqual(param_norm(Deleted()), 0)

    def test_stale_swap_completion_cannot_finish_a_new_request_with_same_token(self):
        synth = SynthControl()
        places = SimpleNamespace(stop=lambda: None, begin_replacement=lambda *args: True, status="")
        old, current = {}, {}
        synth._replace(1, places, None, None, None, old, "failed", "pending")
        synth.reset()
        synth._replace(1, places, None, None, None, current, "failed", "pending")
        old["on_done"](False, "old")
        self.assertEqual(synth.load_state["status"], "pending")
        current["on_done"](False, "current")
        self.assertEqual(synth.load_state["message"], "current")

    def test_instrument_order_and_pigments_export_slots(self):
        layouts = json.loads((ROOT / "mac/NativeSynthKit/Resources/layouts.json").read_text())
        self.assertEqual(layouts["order"], list(SUPPORTED))
        self.assertEqual({key: value["title"] for key, value in layouts["devices"].items()}, SUPPORTED)
        exporter = runpy.run_path(str(ROOT / "scripts/export-pigments-racks.py"))
        params = exporter["build_pigments_default_appc"]()["groups"][0]["parameters"]
        self.assertEqual(len(params), 61)
        self.assertEqual(params[11]["name"], "Voice Pan")
        self.assertEqual(set(PIGMENTS_NKS_SLOT_INDEX.values()), set(range(1, 62)) - {12})
