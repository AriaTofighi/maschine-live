"""Pigments sound design, Live side: identity, index banks, bulk read/write, rebuilds and stale-object cleanup."""
import json
import time
import unittest
from unittest.mock import patch

from virtual_live import (FakeApplication, FakeBrowser, FakeChain, FakeDevice, FakeRack, FakeSong, FakeTrack,
                          PluginParameter, Transport, mk3_rack, pigments_device)
from MK3Live.connection import Session
from MK3Live.pigments import locate, parse_chain_id

OLD, OTHER, NEW = "3fa2c19e0b4d", "0123456789ab", "aabbccddeeff"


class Rig:
    """Track `Synth` = [Rack(OLD), EQ Eight], track `Bass` = [Rack(OTHER)], a browser holding one scratch preset."""

    def __init__(self, defer=False, effects_after=True):
        self.rack = mk3_rack(OLD, "Warm Pad")
        self.eq = FakeDevice("EQ Eight")
        self.synth = FakeTrack("Synth", [self.rack, self.eq] if effects_after else [self.rack])
        self.bass_rack = mk3_rack(OTHER, "Bass Pad")
        self.bass = FakeTrack("Bass", [self.bass_rack])
        self.song = FakeSong(self.synth, self.bass)
        self.browser = FakeBrowser(self.song)
        self.app = FakeApplication(self.browser)
        self.logs = []
        self.transport = Transport(browser=lambda: self.browser, application=lambda: self.app, defer_loads=defer,
                                   log=self.logs.append)
        self.preset = self.browser.add_preset("MK3 Pigments A.adg", NEW)
        self.session = Session("pigments", incremental=False)
        self.last = None
        self.tick()    # Connects the session; connecting resets the page.
        self.go("Device")

    @property
    def pigments(self):
        return self.rack.chains[0].devices[0]

    @property
    def pages(self):
        return self.transport.pages

    def go(self, mode):
        self.transport.apply(dict(action="page.mode", mode=mode), self.song)
        return self.tick()

    def tick(self, force=True):
        if force:
            self.transport.next_state = 0
            self.transport.reconcile_at = 0
        self.transport.tick(self.session, self.song)
        while not self.session.replies.empty():
            reply = self.session.replies.get_nowait()
            if reply["kind"] == "snapshot":
                self.last = reply
        return self.last

    def cmd(self, action, **fields):
        ok = self.transport.apply(dict(action=action, **fields), self.song)
        return ok, self.transport.message

    def rows(self):
        return self.pages.snapshot(self.song)["rows"]

    def page_cmd(self, action, **fields):
        generation = self.pages.snapshot(self.song)["generation"]
        return self.transport.apply(dict(action=action, generation=generation, **fields), self.song)

    def rebuild(self, replace_id=OLD, token=1, **fields):
        return self.cmd("pigments.rebuild", token=token, parts=["Presets", "_Scratch", self.preset.name],
                        replaceId=replace_id, rackName="Fresh Pad", **fields)

    def settle(self, at=10.0):
        """Run the deferred load once Live's GUI has had its 80 ms."""
        with patch("MK3Live.browser.time.monotonic", return_value=at):
            return self.transport.pages.places.tick_pending_load(self.song)


class IdentityTests(unittest.TestCase):
    def test_chain_name_ids(self):
        self.assertEqual(parse_chain_id("Pigments · 3fa2c19e0b4d"), "3fa2c19e0b4d")
        self.assertEqual(parse_chain_id("Pigments · 3FA2C19E0B4D  "), "3fa2c19e0b4d")
        self.assertEqual(parse_chain_id("3fa2c19e0b4d"), "3fa2c19e0b4d")
        for bad in ("Pigments", "Pigments · 3fa2c19e0b4", "Pigments · 3fa2c19e0b4d5", "Pigments · zfa2c19e0b4d", "", None):
            self.assertIsNone(parse_chain_id(bad), bad)

    def test_state_field_shape_and_line_size(self):
        rig = Rig()
        state = rig.tick()
        field = state["pigments"]
        self.assertEqual(list(field), ["id", "chain", "rack", "track", "locked", "nested", "count", "names", "layout", "automated", "scope", "position"])
        self.assertEqual(field["id"], OLD)
        self.assertEqual((field["chain"], field["rack"], field["track"]), ("Pigments · " + OLD, "Warm Pad", "Synth"))
        self.assertEqual((field["locked"], field["nested"], field["automated"], field["scope"]), (False, False, False, "device"))
        self.assertEqual(field["count"], 129)
        self.assertEqual(len(field["names"]), 128)
        self.assertEqual(field["names"][:5], ["Timbre", "Time", "Unstable", "FX", "Param 5"])
        self.assertLess(len(json.dumps(field, ensure_ascii=False).encode()), 6000)
        # The whole snapshot line, as the worker would send it, stays under the host->Live cap too.
        line = json.dumps(state, ensure_ascii=False, separators=(",", ":"))
        self.assertLess(len(line.encode()), 8192)

    def test_managed_names_are_omitted_only_for_the_acknowledged_layout(self):
        rig = Rig()
        field = rig.tick()["pigments"]
        self.assertEqual(len(field["names"]), 128)
        rig.cmd("pigments.bank", scope="device", indices=[1], title="Macros", knownLayout=field["layout"])
        self.assertEqual(rig.tick()["pigments"]["names"], [])
        rig.pigments.parameters[1].name = "Changed"
        rig.pages.pigments.invalidate()
        updated = rig.tick()["pigments"]
        self.assertNotEqual(updated["layout"], field["layout"])
        self.assertEqual(updated["names"][0], "Changed")

    def test_names_are_capped_at_128_and_trimmed(self):
        rig = Rig()
        big = pigments_device(count=400)
        big.parameters[7].name = "N" * 90
        rig.rack.chains[0].devices[0] = big
        big.canonical_parent = rig.rack.chains[0]
        field = rig.tick()["pigments"]
        self.assertEqual((field["count"], len(field["names"])), (400, 128))
        self.assertEqual(len(field["names"][6]), 32)
        self.assertLess(len(json.dumps(field).encode()), 8192)

    def test_null_without_pigments_and_in_other_pages(self):
        rig = Rig()
        rig.song.view.select_device(rig.eq)
        self.assertIsNone(rig.tick()["pigments"])
        rig.song.view.select_device(rig.rack)
        self.assertEqual(rig.tick()["pigments"]["id"], OLD)
        self.assertIsNone(rig.go("Mixer")["pigments"])

    def test_bare_pigments_has_no_id(self):
        rig = Rig()
        bare = pigments_device()
        rig.synth.devices.append(bare)
        bare.canonical_parent = rig.synth
        rig.song.view.select_device(bare)
        field = rig.tick()["pigments"]
        self.assertEqual((field["id"], field["chain"], field["rack"], field["nested"]), (None, "", "", False))

    def test_automated_follows_any_inner_parameter(self):
        rig = Rig()
        self.assertFalse(rig.tick()["pigments"]["automated"])
        rig.pigments.parameters[40].automation_state = 1
        self.assertTrue(rig.tick()["pigments"]["automated"])
        rig.pigments.parameters[40].automation_state = 0
        self.assertFalse(rig.tick()["pigments"]["automated"])

    def test_nested_means_not_the_single_chain_rack_on_the_track(self):
        rig = Rig()
        self.assertFalse(locate(rig.rack, rig.song).nested)
        # A user Rack with other chains.
        user = FakeRack("My Rack", [FakeChain("A", [FakeDevice("Operator")]), FakeChain("Pigments · " + NEW, [pigments_device()])])
        rig.synth.devices.append(user)
        user.canonical_parent = rig.synth
        self.assertTrue(locate(user, rig.song).nested)
        # A Rack inside a Rack.
        inner = mk3_rack(OTHER, "Inner")
        outer = FakeRack("Outer", [FakeChain("c", [inner])])
        rig.synth.devices.append(outer)
        outer.canonical_parent = rig.synth
        self.assertTrue(locate(inner, rig.song).nested)
        self.assertFalse(locate(outer, rig.song) is not None)
        # A chain that also holds an effect would lose it on rebuild.
        rig.rack.chains[0].devices.append(FakeDevice("Reverb"))
        self.assertTrue(locate(rig.rack, rig.song).nested)

    def test_drilled_in_pigments_resolves_its_rack_and_id(self):
        rig = Rig()
        loc = locate(rig.pigments, rig.song)
        self.assertEqual((loc.id, loc.rack, loc.nested), (OLD, rig.rack, False))

    def test_sound_scope_follows_the_pads_instrument(self):
        rig = Rig()
        field = rig.go("Keys")["pigments"]
        self.assertEqual((field["scope"], field["id"], field["locked"]), ("sound", OLD, False))

    def test_locked_flag(self):
        rig = Rig()
        rig.cmd("device.lock")
        self.assertTrue(rig.tick()["pigments"]["locked"])

    def test_unrelated_changes_do_not_resend_pigments(self):
        rig = Rig()
        rig.session = Session("delta", incremental=True)
        rig.tick()      # The full snapshot, with `pigments`.
        self.assertIn("pigments", rig.last)
        rig.song.is_playing = True
        rig.song.tempo = 100.0
        rig.transport.next_state = 0
        rig.transport.reconcile_at = time.monotonic() + 100
        rig.transport.listeners.dirty = True
        rig.transport.tick(rig.session, rig.song)
        change = rig.session.replies.get_nowait()
        self.assertEqual(change["kind"], "delta")
        self.assertNotIn("pigments", change["changes"])


class BankTests(unittest.TestCase):
    def bind(self, rig, indices, scope="device", title="Osc"):
        return rig.cmd("pigments.bank", scope=scope, indices=indices, title=title)

    def test_device_rows_come_from_the_bound_indices(self):
        rig = Rig()
        normal = rig.pages.snapshot(rig.song)
        self.assertEqual(normal["banks"][0], "Bank 1")
        ok, _ = self.bind(rig, [5, 9, None, 130, 2, 3, 4, 6])
        self.assertTrue(ok)
        page = rig.pages.snapshot(rig.song)
        self.assertEqual(page["banks"], ["Osc"])
        self.assertEqual([r["label"] for r in page["rows"]], ["Param 5", "Param 9", "", "", "Time", "Unstable", "FX", "Param 6"])
        self.assertEqual([r["disabled"] for r in page["rows"]], [False, False, True, True, False, False, False, False])
        self.assertIn("value", page["rows"][0])
        self.assertEqual(page["rows"][0]["value"], "0.25")
        self.assertEqual(page["softLabels"], ["Osc"])

    def test_knobs_nudge_touch_and_release_the_bound_parameters(self):
        rig = Rig()
        self.bind(rig, [5, 9, None, None, None, None, None, None])
        target = rig.pigments.parameters[5]
        before = target.value
        self.assertTrue(rig.page_cmd("page.touch", index=0, gesture="g1"))
        self.assertTrue(rig.page_cmd("page.nudge", index=0, delta=10, gesture="g1"))
        self.assertTrue(target.touched)
        self.assertAlmostEqual(target.value, before + 10 / 127)
        self.assertTrue(rig.page_cmd("page.release", index=0, gesture="g1"))
        self.assertFalse(target.touched)
        self.assertFalse(rig.page_cmd("page.nudge", index=2, delta=1))   # Blank slot.
        self.assertIs(rig.pages.last_param[0], target)

    def test_empty_indices_restore_normal_banks(self):
        rig = Rig()
        self.bind(rig, [5])
        self.assertEqual(rig.pages.snapshot(rig.song)["banks"], ["Osc"])
        self.assertTrue(self.bind(rig, [])[0])
        self.assertEqual(rig.pages.snapshot(rig.song)["banks"][0], "Bank 1")

    def test_bad_requests_are_refused(self):
        rig = Rig()
        for fields in (dict(scope="rack", indices=[1]), dict(scope="device", indices=[1] * 9),
                       dict(scope="device", indices=["1"]), dict(scope="device", indices=[1.5]),
                       dict(scope="device", indices=[True]), dict(scope="device", indices="1")):
            self.assertFalse(rig.cmd("pigments.bank", title="x", **fields)[0], fields)
        self.assertIsNone(rig.pages.pigments.bank)
        rig.song.view.select_device(rig.eq)
        self.assertFalse(self.bind(rig, [1])[0])   # No Pigments focused.

    def test_a_device_change_clears_the_binding(self):
        rig = Rig()
        self.bind(rig, [5])
        rig.song.view.select_device(rig.eq)
        self.assertNotEqual(rig.pages.snapshot(rig.song)["banks"], ["Osc"])
        self.assertIsNone(rig.pages.pigments.bank)
        rig.song.view.select_device(rig.rack)
        self.assertNotEqual(rig.pages.snapshot(rig.song)["banks"], ["Osc"])

    def test_sound_scope_drives_the_pad_pages_and_leaves_the_device_page_alone(self):
        rig = Rig()
        self.assertTrue(self.bind(rig, [6, 7], scope="sound", title="Sound")[0])
        self.assertEqual(rig.pages.snapshot(rig.song)["banks"][0], "Bank 1")   # Device page unaffected.
        rig.go("Keys")
        sound = rig.last["sound"]
        self.assertEqual(sound["banks"][0], "Sound")
        self.assertEqual(sound["banks"][1], "Bank 1")   # Live's own banks follow, for SHIFT + < >.
        self.assertEqual([r["label"] for r in sound["rows"][:3]], ["Param 6", "Param 7", ""])
        generation = sound["generation"]
        self.assertTrue(rig.transport.apply(dict(action="sound.touch", index=0, gesture="s", generation=generation), rig.song))
        self.assertTrue(rig.transport.apply(dict(action="sound.nudge", index=0, delta=5, gesture="s", generation=generation), rig.song))
        self.assertTrue(rig.pigments.parameters[6].touched)
        self.assertGreater(rig.pigments.parameters[6].value, 0.25)
        # Moving the sound to another device clears the binding.
        rig.synth.devices.insert(0, FakeDevice("Operator"))
        rig.pages.sound.bank_cache = None
        rig.tick()
        self.assertIsNone(rig.pages.pigments.bank)

    def test_perform_strip_plays_the_touched_bound_knob(self):
        rig = Rig()
        self.bind(rig, [8])
        self.assertTrue(rig.cmd("perform.set", value=1.0)[0])
        self.assertEqual(rig.pigments.parameters[8].value, 1.0)


class ReadSetTests(unittest.TestCase):
    def test_full_window_read_publishes_token_and_normalised_values(self):
        rig = Rig()
        rig.pigments.parameters[3].value = 0.75
        steps = PluginParameter("Step", 2.0, 0.0, 4.0)
        rig.pigments.parameters[4] = steps
        self.assertTrue(rig.cmd("pigments.read", token=7, start=1, count=128)[0])
        read = rig.tick()["pigmentsRead"]
        self.assertEqual((read["token"], read["start"]), (7, 1))
        self.assertLess(len(json.dumps(read).encode()), 1500)
        seen = read["values"]
        self.assertEqual(len(seen), 128)
        self.assertEqual(seen[2], 0.75)
        self.assertEqual(seen[3], 0.5)   # Normalised against the parameter's own range.

    def test_read_clamps_count_and_rejects_bad_arguments(self):
        rig = Rig()
        rig.cmd("pigments.read", token=1, start=120, count=99)
        self.assertEqual(len(rig.tick()["pigmentsRead"]["values"]), 9)
        for fields in (dict(token="1", start=0, count=1), dict(token=1, start=-1, count=1), dict(token=1, start=0, count=None)):
            self.assertFalse(rig.cmd("pigments.read", **fields)[0], fields)
        rig.song.view.select_device(rig.eq)
        self.assertFalse(rig.cmd("pigments.read", token=2, start=0, count=1)[0])

    def test_full_window_write_is_one_undo_group(self):
        rig = Rig()
        with patch.object(rig.song, "begin_undo_step", wraps=rig.song.begin_undo_step) as begin, \
                patch.object(rig.song, "end_undo_step", wraps=rig.song.end_undo_step) as end:
            self.assertTrue(rig.cmd("pigments.set", values=[[i, 0.5] for i in range(1, 129)])[0])
            begin.assert_called_once_with()
            end.assert_called_once_with()

    def test_set_clamps_validates_and_ignores_bad_indices(self):
        rig = Rig()
        params = rig.pigments.parameters
        params[6].is_enabled = False
        params[7] = PluginParameter("Wave", 0.0, 0.0, 3.0, items=("Sine", "Saw", "Square", "Noise"))
        values = [[1, 1.5], [2, -3], [3, 0.5], [0, 0.9], [129, 0.9], [-1, 0.9], ["4", 0.9], [5, "x"], [5, True],
                  [5, float("nan")], [6, 0.9], [7, 0.34], [8], "bad", [9, 0.2, 1]]
        self.assertTrue(rig.cmd("pigments.set", values=values)[0])
        self.assertEqual((params[1].value, params[2].value, params[3].value), (1.0, 0.0, 0.5))
        self.assertEqual(params[0].value, 1.0)                  # Device On untouched.
        self.assertEqual(params[4].value, 0.25)
        self.assertEqual(params[5].value, 0.25)
        self.assertEqual(params[6].value, 0.25)                 # Disabled (automated or mapped) parameters are skipped.
        self.assertEqual(params[7].value, 1.0)                  # Quantised parameters land on a step.
        self.assertEqual(params[9].value, 0.25)

    def test_set_refuses_oversize_malformed_or_empty_targets(self):
        rig = Rig()
        self.assertFalse(rig.cmd("pigments.set", values=[[1, 0.5]] * 129)[0])
        self.assertFalse(rig.cmd("pigments.set", values="x")[0])
        self.assertFalse(rig.cmd("pigments.set", values=[[0, 0.5], [999, 0.5]])[0])
        self.assertTrue(rig.cmd("pigments.set", values=[])[0])
        rig.song.view.select_device(rig.eq)
        self.assertFalse(rig.cmd("pigments.set", values=[[1, 0.5]])[0])

    def test_reads_and_writes_follow_the_bound_pigments_on_other_pages(self):
        rig = Rig()
        rig.cmd("pigments.bank", scope="device", indices=[5], title="x")
        rig.go("Mixer")
        self.assertTrue(rig.cmd("pigments.set", values=[[5, 1.0]])[0])
        self.assertEqual(rig.pigments.parameters[5].value, 1.0)
        self.assertTrue(rig.cmd("pigments.read", token=9, start=5, count=1)[0])
        self.assertEqual(rig.last is not None and rig.tick(), rig.last)
        self.assertEqual(rig.pages.pigments.read_state["values"], [1.0])


    def test_a_bank_on_another_pigments_never_takes_reads_or_writes_from_the_focused_one(self):
        # A new Pigments is in focus before the host re-sends its bank: values must not go to the old one.
        rig = Rig()
        rig.cmd("pigments.bank", scope="device", indices=[5], title="x")
        rig.song.view.selected_track = rig.bass
        bass = rig.bass_rack.chains[0].devices[0]
        before = rig.pigments.parameters[5].value
        self.assertTrue(rig.cmd("pigments.set", values=[[5, 1.0]])[0])
        self.assertEqual(bass.parameters[5].value, 1.0)
        self.assertEqual(rig.pigments.parameters[5].value, before)
        self.assertIsNone(rig.pages.pigments.bank)
        # Naming the device: the focused Pigments with another id is refused.
        ok, message = rig.cmd("pigments.read", token=3, start=5, count=1, id=17, deviceId=OLD)
        self.assertFalse(ok)
        self.assertEqual(message, "No Pigments here")
        self.assertTrue(rig.cmd("pigments.read", token=4, start=5, count=1, id=18, deviceId=OTHER)[0])
        self.assertEqual(rig.pages.pigments.read_state["values"], [1.0])


class StaleReferenceTests(unittest.TestCase):
    def test_a_deleted_bound_pigments_falls_back_instead_of_raising(self):
        rig = Rig()
        rig.cmd("pigments.bank", scope="device", indices=[5], title="x")
        bound = rig.pigments

        class Gone:
            def __init__(self):
                self.canonical_parent = bound.canonical_parent
            @property
            def parameters(self):
                raise RuntimeError("Invalid Live object")

        rig.pages.pigments.bank.pigments = Gone()
        self.assertTrue(rig.cmd("pigments.set", values=[[5, 1.0]])[0])      # Falls back to the focused Pigments.
        self.assertEqual(rig.pigments.parameters[5].value, 1.0)
        self.assertIsNone(rig.pages.pigments.bank)

    def test_a_focused_device_that_raises_gives_no_pigments_field(self):
        rig = Rig()

        class Dead(FakeDevice):
            @property
            def chains(self):
                raise RuntimeError("Invalid Live object")
            can_have_chains = True

        dead = Dead("Dead")
        rig.synth.devices.append(dead)
        dead.canonical_parent = rig.synth
        rig.song.view.select_device(dead)
        self.assertIsNone(rig.tick()["pigments"])

    def test_disconnect_forgets_rebuilds_banks_and_reads(self):
        rig = Rig(defer=True)
        with patch("MK3Live.browser.time.monotonic", return_value=10.0):
            rig.rebuild()
        rig.cmd("pigments.read", token=1, start=1, count=1)
        rig.transport.disconnect()
        pigments = rig.pages.pigments
        self.assertEqual((pigments.inflight, pigments.read_state, pigments.rebuild_state, pigments.bank), (None,) * 4)
        self.assertIsNone(rig.pages.places.pending_load)


class RebuildTests(unittest.TestCase):
    def test_new_device_lands_at_the_old_position_with_effects_after_it(self):
        for effects in ([], ["EQ Eight"], ["EQ Eight", "Reverb"]):
            rig = Rig(effects_after=False)
            rig.synth.devices.extend(FakeDevice(n) for n in effects)
            ok, _ = rig.rebuild()
            self.assertTrue(ok)
            self.assertEqual([d.name for d in rig.synth.devices], ["Fresh Pad"] + effects)
            self.assertIsNot(rig.synth.devices[0], rig.rack)
            self.assertEqual(rig.synth.devices[0].chains[0].name, "Pigments · " + NEW)

    def test_rebuild_keeps_a_position_in_the_middle_and_orders_load_move_delete(self):
        rig = Rig()
        first = FakeDevice("Arp")
        rig.synth.devices.insert(0, first)
        first.canonical_parent = rig.synth
        rig.song.log.clear()
        self.assertTrue(rig.rebuild()[0])
        self.assertEqual([d.name for d in rig.synth.devices], ["Arp", "Fresh Pad", "EQ Eight"])
        self.assertEqual([e[0] for e in rig.song.log if e[0] != "select_device"], ["load", "move", "delete"])
        self.assertEqual(rig.song.log[1][3], 1)
        self.assertEqual(rig.rack.name, "Warm Pad")     # The old device itself wasn't renamed.
        self.assertEqual(len(rig.song.undo_stack), 1)   # One undo step for the whole rebuild.
        self.assertEqual(rig.transport.pages.places.status, "Rebuilt Fresh Pad → Synth")

    def test_live_replacing_the_instrument_in_place_still_completes_the_rebuild(self):
        rig = Rig()
        rig.browser.replace_instrument = True
        rig.go("Device")
        rig.cmd("device.lock")
        ok, message = rig.rebuild()
        self.assertTrue(ok, message)
        self.assertEqual([d.name for d in rig.synth.devices], ["Fresh Pad", "EQ Eight"])
        self.assertEqual(rig.synth.devices[0].chains[0].name, "Pigments · " + NEW)
        self.assertNotIn("delete", [e[0] for e in rig.song.log])
        self.assertEqual(len(rig.song.undo_stack), 1)
        self.assertFalse(any("undone" in str(l) for l in rig.logs))
        self.assertIs(rig.pages.locked_device, rig.synth.devices[0])    # LOCK follows the in-place replacement.

    def test_an_in_place_replacement_that_compares_equal_to_the_old_device_still_completes(self):
        rig = Rig()
        rig.browser.replace_instrument = rig.browser.aliased_wrapper = True
        ok, message = rig.rebuild()
        self.assertTrue(ok, message)
        self.assertEqual([d.name for d in rig.synth.devices], ["Fresh Pad", "EQ Eight"])
        self.assertEqual(rig.synth.devices[0].chains[0].name, "Pigments · " + NEW)
        self.assertNotIn("delete", [e[0] for e in rig.song.log])

    def test_a_browser_load_replacing_in_place_is_named_after_the_preset(self):
        rig = Rig()
        rig.browser.replace_instrument = rig.browser.aliased_wrapper = True
        rig.cmd("browser.load_file", parts=["Presets", "_Scratch", rig.preset.name], rackName="Init Analog")
        self.assertEqual([d.name for d in rig.synth.devices], ["Init Analog", "EQ Eight"])

    def test_undo_brings_back_the_old_device_and_its_id(self):
        rig = Rig()
        rig.rebuild()
        rig.song.undo()
        self.assertEqual(rig.synth.devices, [rig.rack, rig.eq])
        self.assertEqual(locate(rig.synth.devices[0], rig.song).id, OLD)

    def test_new_device_is_found_wherever_live_inserted_it(self):
        rig = Rig()
        rig.browser.after_selected = True   # Live inserts after the selected device.
        self.assertTrue(rig.rebuild()[0])
        self.assertEqual([d.name for d in rig.synth.devices], ["Fresh Pad", "EQ Eight"])

    def test_without_move_device_the_rebuild_still_lands_and_says_so_when_the_position_moved(self):
        rig = Rig()
        rig.synth.devices.insert(0, FakeDevice("Arp"))
        rig.synth.devices[0].canonical_parent = rig.synth
        saved = FakeSong.move_device
        del FakeSong.move_device    # Live versions without Song.move_device.
        try:
            self.assertTrue(rig.rebuild()[0])
        finally:
            FakeSong.move_device = saved
        self.assertEqual([d.name for d in rig.synth.devices], ["Arp", "EQ Eight", "Fresh Pad"])
        self.assertIn("position not kept", rig.transport.pages.places.status)

    def test_two_pigments_on_one_track_are_targeted_by_id(self):
        rig = Rig()
        second = mk3_rack(NEW[::-1], "Second")
        rig.synth.devices.insert(1, second)
        second.canonical_parent = rig.synth
        self.assertTrue(rig.rebuild(replace_id=NEW[::-1])[0])
        self.assertEqual([d.name for d in rig.synth.devices], ["Warm Pad", "Fresh Pad", "EQ Eight"])
        self.assertIs(rig.synth.devices[0], rig.rack)
        self.assertNotIn(second, rig.synth.devices)

    def test_without_an_id_the_focused_pigments_is_rebuilt(self):
        rig = Rig()
        second = mk3_rack(NEW[::-1], "Second")
        rig.synth.devices.insert(1, second)
        second.canonical_parent = rig.synth
        rig.song.view.select_device(second)
        self.assertTrue(rig.rebuild(replace_id=None)[0])
        self.assertEqual([d.name for d in rig.synth.devices], ["Warm Pad", "Fresh Pad", "EQ Eight"])

    def test_unknown_id_and_ambiguous_ids_are_refused(self):
        rig = Rig()
        ok, message = rig.rebuild(replace_id="ffffffffffff")
        self.assertFalse(ok)
        self.assertIn("isn't in the Set", message)
        twin = mk3_rack(OLD, "Copy")        # Track duplication keeps the state, so the same id.
        rig.bass.devices.append(twin)
        twin.canonical_parent = rig.bass
        rig.pages.locked_device = None
        rig.song.view.select_device(rig.eq)  # Nothing focused to break the tie... except the selected track.
        ok, _ = rig.rebuild()
        self.assertTrue(ok)                  # Narrowed to the selected track's device.
        self.assertIn(twin, rig.bass.devices)

    def test_ambiguous_twins_with_no_focus_are_refused(self):
        rig = Rig()
        twin = mk3_rack(OLD, "Copy")
        rig.bass.devices.append(twin)
        twin.canonical_parent = rig.bass
        rig.song.view.selected_track = rig.song.master_track
        rig.pages.mode = "Mixer"
        ok, message = rig.rebuild()
        self.assertFalse(ok)
        self.assertIn("share", message)
        self.assertEqual(rig.synth.devices, [rig.rack, rig.eq])

    def test_nested_pigments_is_not_rebuilt(self):
        rig = Rig()
        rig.rack.chains[0].devices.append(FakeDevice("Reverb"))
        ok, message = rig.rebuild()
        self.assertFalse(ok)
        self.assertIn("own Rack", message)
        self.assertEqual(rig.synth.devices, [rig.rack, rig.eq])

    def test_bad_arguments(self):
        rig = Rig()
        for fields in (dict(token="1"), dict(parts=[]), dict(parts=["x", 3]), dict(replaceId=5), dict(rackName=None)):
            base = dict(token=1, parts=["Presets", "_Scratch", rig.preset.name], replaceId=OLD, rackName="n")
            base.update(fields)
            self.assertFalse(rig.cmd("pigments.rebuild", **base)[0], fields)

    def test_unindexed_preset_asks_the_host_to_retry(self):
        rig = Rig()
        ok, message = rig.cmd("pigments.rebuild", token=1, parts=["Presets", "_Scratch", "Missing.adg"], replaceId=OLD, rackName="n")
        self.assertFalse(ok)
        self.assertTrue(rig.transport.retry)
        self.assertEqual(rig.synth.devices, [rig.rack, rig.eq])

    def test_result_state_reports_the_outcome_with_the_token(self):
        rig = Rig()
        rig.rebuild(token=7)
        state = rig.tick()
        self.assertEqual(state["pigmentsRebuild"]["token"], 7)
        self.assertEqual(state["pigmentsRebuild"]["status"], "done")
        self.assertEqual(state["pigments"]["id"], NEW)

    def test_hot_swap_is_exited_before_the_load(self):
        rig = Rig()
        rig.browser.hotswap_target = rig.eq
        self.assertTrue(rig.rebuild()[0])
        self.assertIsNone(rig.browser.hotswap_target)
        self.assertEqual([d.name for d in rig.synth.devices], ["Fresh Pad", "EQ Eight"])

    def test_stuck_hot_swap_is_reported_not_retried(self):
        rig = Rig()
        rig.browser.hotswap_target = rig.eq
        rig.app.view.toggle_browse = lambda: None
        ok, message = rig.rebuild()
        self.assertFalse(ok)
        self.assertIn("Hot-Swap", message)
        self.assertEqual(rig.synth.devices, [rig.rack, rig.eq])
        self.assertFalse([e for e in rig.song.log if e[0] == "load"])
        self.assertEqual(rig.tick()["pigmentsRebuild"]["status"], "failed")
        self.assertTrue(rig.rebuild(token=2)[0] is False)   # Still stuck, but not "already running".

    def test_misdirected_load_is_undone_and_reported(self):
        rig = Rig()
        rig.browser.misdirect = rig.bass
        ok, message = rig.rebuild()
        self.assertFalse(ok)
        self.assertIn("instead of Synth", message)
        self.assertIn("undone", message)
        self.assertEqual(rig.synth.devices, [rig.rack, rig.eq])
        self.assertEqual(rig.bass.devices, [rig.bass_rack])
        self.assertEqual([e[0] for e in rig.song.log if e[0] in ("load", "undo", "delete", "move")], ["load", "undo"])
        self.assertEqual(rig.tick()["pigmentsRebuild"]["status"], "failed")
        self.assertIsNone(rig.pages.pigments.inflight)
        # Never a silent retry: the next rebuild is the user's choice.
        self.assertEqual(len([e for e in rig.song.log if e[0] == "load"]), 1)

    def test_load_that_adds_nothing_keeps_the_old_device(self):
        rig = Rig()
        rig.browser.load_item = lambda item: None
        ok, message = rig.rebuild()
        self.assertFalse(ok)
        self.assertEqual(rig.synth.devices, [rig.rack, rig.eq])

    def test_failed_delete_undoes_the_whole_step(self):
        rig = Rig()
        def refuse(index):
            raise RuntimeError("no")
        rig.synth.delete_device = refuse
        ok, message = rig.rebuild()
        self.assertFalse(ok)
        self.assertIn("undone", message)
        self.assertEqual(rig.synth.devices, [rig.rack, rig.eq])

    def test_lock_on_another_track_rebuilds_there_and_restores_the_selection(self):
        rig = Rig()
        slot = object()
        rig.song.view.highlighted_clip_slot = slot
        rig.pages.locked_device = rig.bass_rack
        rig.tick()
        ok, _ = rig.rebuild(replace_id=OTHER)
        self.assertTrue(ok)
        self.assertEqual([d.name for d in rig.bass.devices], ["Fresh Pad"])
        self.assertEqual(rig.synth.devices, [rig.rack, rig.eq])
        self.assertIs(rig.song.view.selected_track, rig.synth)
        self.assertIs(rig.song.view.highlighted_clip_slot, slot)
        self.assertIs(rig.pages.locked_device, rig.bass.devices[0])
        self.assertEqual([e[1] for e in rig.song.log if e[0] == "load"], [rig.preset.name])
        self.assertEqual([e[2] for e in rig.song.log if e[0] == "load"], ["Bass"])
        state = rig.tick()
        self.assertEqual((state["pigments"]["id"], state["pigments"]["locked"], state["pigments"]["track"]), (NEW, True, "Bass"))

    def test_lock_on_the_rebuilt_device_survives_on_the_same_track(self):
        rig = Rig()
        rig.pages.locked_device = rig.pigments    # Locked on the inner Pigments, not the Rack.
        self.assertTrue(rig.rebuild()[0])
        self.assertIs(rig.pages.locked_device, rig.synth.devices[0])

    def test_lock_on_an_unrelated_device_is_left_alone(self):
        rig = Rig()
        rig.pages.locked_device = rig.eq
        self.assertTrue(rig.rebuild()[0])
        self.assertIs(rig.pages.locked_device, rig.eq)

    def test_deferred_rebuild_waits_for_the_settle_time_and_rejects_a_second_one(self):
        rig = Rig(defer=True)
        with patch("MK3Live.browser.time.monotonic", return_value=10.0):
            ok, message = rig.rebuild(token=1)
            self.assertTrue(ok)
            self.assertIn("Rebuilding", message + rig.transport.pages.places.status.replace("Loading", "Rebuilding"))
            self.assertEqual(rig.synth.devices, [rig.rack, rig.eq])   # Nothing loaded yet.
            ok, message = rig.rebuild(token=2)
            self.assertFalse(ok)
            self.assertIn("already running", message)
            self.assertFalse(rig.settle(10.03))
        self.assertEqual(rig.pages.pigments.rebuild_state["status"], "pending")
        self.assertTrue(rig.settle(10.1))
        self.assertEqual([d.name for d in rig.synth.devices], ["Fresh Pad", "EQ Eight"])
        self.assertEqual(rig.pages.pigments.rebuild_state, dict(token=1, status="done", message="Rebuilt Fresh Pad → Synth"))
        self.assertTrue(rig.rebuild(token=3, replace_id=NEW)[0])   # Free again, and the new id is what's on the track.

    def test_deferred_rebuild_cancels_when_the_user_changes_track(self):
        rig = Rig(defer=True)
        with patch("MK3Live.browser.time.monotonic", return_value=10.0):
            self.assertTrue(rig.rebuild()[0])
        rig.song.view.selected_track = rig.bass    # The user moves on during the settle window.
        self.assertTrue(rig.settle(10.1))
        self.assertEqual(rig.synth.devices, [rig.rack, rig.eq])
        self.assertIs(rig.song.view.selected_track, rig.bass)   # Their choice isn't overridden.
        self.assertEqual(rig.pages.pigments.rebuild_state["status"], "failed")
        self.assertIn("cancelled", rig.pages.places.load_notice["text"])
        self.assertIsNone(rig.pages.pigments.inflight)

    def test_deferred_rebuild_whose_device_vanished_is_cancelled(self):
        rig = Rig(defer=True)
        with patch("MK3Live.browser.time.monotonic", return_value=10.0):
            self.assertTrue(rig.rebuild()[0])
        rig.synth.devices.remove(rig.rack)
        self.assertTrue(rig.settle(10.1))
        self.assertEqual([d.name for d in rig.synth.devices], ["EQ Eight"])
        self.assertEqual(rig.pages.pigments.rebuild_state["status"], "failed")

    def test_deferred_lock_rebuild_borrows_the_track_only_for_the_load(self):
        rig = Rig(defer=True)
        rig.pages.locked_device = rig.bass_rack
        with patch("MK3Live.browser.time.monotonic", return_value=10.0):
            self.assertTrue(rig.rebuild(replace_id=OTHER)[0])
        self.assertIs(rig.song.view.selected_track, rig.bass)
        self.assertTrue(rig.settle(10.1))
        self.assertIs(rig.song.view.selected_track, rig.synth)
        self.assertEqual([d.name for d in rig.bass.devices], ["Fresh Pad"])
        self.assertIs(rig.pages.locked_device, rig.bass.devices[0])

    def test_rename_best_effort(self):
        rig = Rig()
        self.assertTrue(rig.cmd("pigments.rename", name="Lead")[0])
        self.assertEqual(rig.rack.name, "Lead")
        self.assertFalse(rig.cmd("pigments.rename", name="  ")[0])


class StaleObjectTests(unittest.TestCase):
    def test_everything_pointing_at_the_old_device_is_reset(self):
        rig = Rig()
        rig.cmd("pigments.bank", scope="device", indices=[5, 6], title="x")
        rig.cmd("pigments.read", token=1, start=1, count=4)
        rig.pages.snapshot(rig.song)
        rig.page_cmd("page.touch", index=0, gesture="g")
        rig.page_cmd("page.nudge", index=0, delta=1, gesture="g")
        old_param = rig.pigments.parameters[5]
        self.assertTrue(old_param.touched)
        rig.pages.rack_stack.append((rig.rack, 0))
        rig.pages.sound.bank_cache = ("k", [])
        rig.pages.sound.last_param = (old_param, 1.0)
        generation = rig.pages.generation
        self.assertTrue(rig.rebuild()[0])
        pages = rig.pages
        self.assertFalse(old_param.touched)                  # The gesture was closed before the device went away.
        self.assertEqual(pages.gestures, {})
        self.assertEqual(pages.rack_stack, [])
        self.assertIsNone(pages.last_param)
        self.assertIsNone(pages.bank_cache)
        self.assertIsNone(pages.sound.bank_cache)
        self.assertIsNone(pages.sound.last_param)
        self.assertIsNone(pages.pigments.bank)
        self.assertIsNone(pages.pigments.read_state)
        self.assertEqual(pages.formatted, [])
        self.assertEqual(pages.device_bank, 0)
        # The host's old Device-page generation no longer matches.
        state = rig.tick()
        self.assertNotEqual(state["page"]["generation"], generation)
        self.assertFalse(rig.transport.apply(dict(action="page.nudge", index=0, delta=1, generation=generation), rig.song))
        self.assertEqual(state["page"]["banks"][0], "Bank 1")

    def test_load_file_replacement_resets_the_same_state(self):
        rig = Rig()
        rig.pages.rack_stack.append((rig.rack, 0))
        rig.pages.locked_device = rig.rack
        rig.cmd("pigments.bank", scope="device", indices=[5], title="x")
        ok, _ = rig.cmd("browser.load_file", parts=["Presets", "_Scratch", rig.preset.name])
        self.assertTrue(ok)
        self.assertEqual(rig.pages.rack_stack, [])
        self.assertIsNone(rig.pages.pigments.bank)
        self.assertIs(rig.pages.locked_device, rig.synth.devices[0])
        self.assertEqual(rig.synth.devices[0].chains[0].name, "Pigments · " + NEW)


class LoadFileTests(unittest.TestCase):
    parts = ["Presets", "_Scratch", "MK3 Pigments A.adg"]

    def test_replacement_is_load_move_delete_in_one_undo_step_and_keeps_the_slot(self):
        rig = Rig()
        rig.song.log.clear()
        ok, _ = rig.cmd("browser.load_file", parts=self.parts)
        self.assertTrue(ok)
        self.assertEqual([d.name for d in rig.synth.devices], ["Scratch", "EQ Eight"])
        self.assertEqual([e[0] for e in rig.song.log if e[0] != "select_device"], ["load", "move", "delete"])
        self.assertEqual(len(rig.song.undo_stack), 1)
        self.assertEqual(rig.transport.message, "Loaded MK3 Pigments A.adg → Synth")

    def test_a_specific_pigments_is_replaced_not_the_first_one(self):
        rig = Rig()
        second = mk3_rack(NEW[::-1], "Second")
        rig.synth.devices.insert(1, second)
        second.canonical_parent = rig.synth
        ok, _ = rig.cmd("browser.load_file", parts=self.parts, replaceId=NEW[::-1])
        self.assertTrue(ok)
        self.assertEqual([d.name for d in rig.synth.devices], ["Warm Pad", "Scratch", "EQ Eight"])
        self.assertIs(rig.synth.devices[0], rig.rack)

    def test_focused_device_is_replaced_when_there_are_several(self):
        rig = Rig()
        second = mk3_rack(NEW[::-1], "Second")
        rig.synth.devices.insert(1, second)
        second.canonical_parent = rig.synth
        rig.song.view.select_device(second)
        rig.cmd("browser.load_file", parts=self.parts)
        self.assertEqual([d.name for d in rig.synth.devices], ["Warm Pad", "Scratch", "EQ Eight"])

    def test_two_pigments_and_no_focus_replace_nothing(self):
        rig = Rig()
        second = mk3_rack(NEW[::-1], "Second")
        rig.synth.devices.insert(1, second)
        second.canonical_parent = rig.synth
        rig.synth.view.selected_device = rig.eq
        rig.pages.mode = "Mixer"
        rig.cmd("browser.load_file", parts=self.parts)
        self.assertEqual([d.name for d in rig.synth.devices], ["Warm Pad", "Second", "EQ Eight", "Scratch"])

    def test_rack_name_is_applied_on_replacing_and_empty_track_loads(self):
        rig = Rig()
        rig.cmd("browser.load_file", parts=self.parts, rackName="Glass Keys")
        self.assertEqual([d.name for d in rig.synth.devices], ["Glass Keys", "EQ Eight"])
        self.assertEqual(rig.transport.message, "Loaded Glass Keys → Synth")
        rig.synth.devices[:] = [rig.eq]
        rig.cmd("browser.load_file", parts=self.parts, rackName="Bright Bell")
        self.assertEqual([d.name for d in rig.synth.devices], ["EQ Eight", "Bright Bell"])

    def test_plain_track_just_loads(self):
        rig = Rig()
        rig.synth.devices[:] = [rig.eq]
        rig.cmd("browser.load_file", parts=self.parts)
        self.assertEqual([d.name for d in rig.synth.devices], ["EQ Eight", "Scratch"])

    def test_misdirected_replacement_leaves_the_old_pigments(self):
        rig = Rig()
        rig.browser.misdirect = rig.bass
        ok, _ = rig.cmd("browser.load_file", parts=self.parts)
        self.assertFalse(ok)
        self.assertEqual(rig.synth.devices, [rig.rack, rig.eq])
        self.assertEqual(rig.bass.devices, [rig.bass_rack])


class ListenerTests(unittest.TestCase):
    def test_device_page_watches_the_inner_parameters_and_the_chain_name(self):
        rig = Rig()
        rig.tick()
        self.assertEqual(rig.pigments.listener_count("parameters"), 1)
        self.assertEqual(rig.rack.chains[0].listener_count("name"), 1)
        self.assertEqual(rig.rack.listener_count("parameters"), 1)

    def test_sound_pages_watch_them_too(self):
        rig = Rig()
        rig.go("Keys")
        rig.tick()
        self.assertEqual(rig.pigments.listener_count("parameters"), 1)
        self.assertEqual(rig.rack.chains[0].listener_count("name"), 1)

    def test_a_chain_rename_republishes_the_id(self):
        rig = Rig()
        rig.tick()
        rig.rack.chains[0].name = "Pigments · " + NEW
        rig.rack.chains[0].fire("name")
        self.assertTrue(rig.transport.listeners.rebind)
        self.assertEqual(rig.tick(force=False)["pigments"]["id"], NEW)

    def test_a_parameter_list_change_republishes_the_names(self):
        rig = Rig()
        rig.tick()
        rig.pigments.parameters.append(PluginParameter("Extra"))
        rig.pigments.parameters[1].name = "Cutoff"
        rig.pigments.fire("parameters")
        field = rig.tick(force=False)["pigments"]
        self.assertEqual(field["count"], 130)
        self.assertEqual(len(field["names"]), 128)
        self.assertEqual(field["names"][0], "Cutoff")

    def test_listeners_follow_the_rebuilt_device(self):
        rig = Rig()
        rig.tick()
        old_pigments, old_chain = rig.pigments, rig.rack.chains[0]
        rig.rebuild()
        rig.tick()
        new_rack = rig.synth.devices[0]
        self.assertEqual(old_pigments.listener_count("parameters"), 0)
        self.assertEqual(old_chain.listener_count("name"), 0)
        self.assertEqual(new_rack.chains[0].devices[0].listener_count("parameters"), 1)
        self.assertEqual(new_rack.chains[0].listener_count("name"), 1)


if __name__ == "__main__":
    unittest.main()
