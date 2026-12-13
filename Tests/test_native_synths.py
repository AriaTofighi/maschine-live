"""Live's native synths, Live side: identity, index banks, watched values, properties, Wavetable's matrix, bulk
read/write, fresh devices from Live's browser and stale-object safety."""
import json
import unittest
from types import SimpleNamespace
from unittest.mock import patch

from virtual_live import FakeApplication, FakeBrowser, FakeChain, FakeDevice, FakeRack, FakeSong, FakeTrack, PluginParameter
from MK3Live.browser import Places
from MK3Live.connection import Session
from MK3Live.controller import Transport
from MK3Live.native_synths import SUPPORTED, SynthControl, WAVETABLE_SOURCES, locate, wrapped

_POINTERS = iter(range(1000, 100000))


class FakeSynth(FakeDevice):
    """A native synth: `original_name`s, quantized parameters with items, LOM properties, Wavetable's matrix."""

    def __init__(self, cls="InstrumentVector", names=None, name=None):
        names = names or ["Device On", "Osc 1 Pos", "Osc 1 Transp", "Flt 1 Freq", "Flt 1 Res", "Flt 1 Type",
                          "Amp Attack", "Amp Decay", "Amp Sustain", "Amp Release", "Osc 2 On", "Volume"]
        params = []
        for i, n in enumerate(names):
            if n.endswith("Type"):
                params.append(PluginParameter(n, 1, 0, 2, items=("Lowpass", "Highpass", "Bandpass")))
            elif n.endswith(" On"):
                params.append(PluginParameter(n, 1, 0, 1, items=("Off", "On")))
            elif n == "Flt 1 Freq":
                params.append(PluginParameter(n, 1000.0, 20.0, 20000.0))
            else:
                params.append(PluginParameter(n, 0.25))
        super().__init__(name or SUPPORTED[cls], params)
        self.class_name = cls
        self._live_ptr = next(_POINTERS)
        self.type = 1
        if cls == "InstrumentVector":
            self.filter_routing = 0
            self.mono_poly = 1
            self.poly_voices = 6
            self.unison_voice_count = 2
            self.visible_modulation_target_names = []
            self.amounts = {}
        if cls == "Drift":
            self.voice_mode_index = 0
            self.voice_mode_list = ("Poly", "Mono", "Stereo", "Unison")
            self.mod_matrix_source_1_index = 0
            self.mod_matrix_source_1_list = ("None", "Env 1", "Env 2", "LFO")

    # Wavetable's matrix
    def is_parameter_modulatable(self, param):
        return param.name != "Volume"

    def add_parameter_to_modulation_matrix(self, param):
        self.visible_modulation_target_names = list(self.visible_modulation_target_names) + [param.name]
        self.fire("visible_modulation_target_names")

    def get_modulation_value(self, target, source):
        if not 0 <= source < len(WAVETABLE_SOURCES):
            raise IndexError(source)
        return self.amounts.get((target, source), 0.0)

    def set_modulation_value(self, target, source, value):
        self.amounts[(target, source)] = value


def operator_names(count=130):
    return ["Device On"] + ["Op Param %d" % i for i in range(1, count)]


class Rig:
    """Track `Keys` = [Wavetable, EQ Eight], track `Bass` = [Drift]."""

    def __init__(self, defer=False):
        self.wavetable = FakeSynth()
        self.eq = FakeDevice("EQ Eight")
        self.eq.class_name = "Eq8"
        self.eq.type = 2
        self.keys = FakeTrack("Keys", [self.wavetable, self.eq])
        self.drift = FakeSynth("Drift", ["Device On", "Osc 1 Wave", "LP Freq", "Mod Source 1", "Volume"])
        self.bass = FakeTrack("Bass", [self.drift])
        self.song = FakeSong(self.keys, self.bass)
        self.browser = FakeBrowser(self.song)
        self.browser.instruments = SimpleNamespace(children=[
            SimpleNamespace(name=n, is_loadable=True, is_folder=True, cls=c, iter_children=[]) for c, n in SUPPORTED.items()])
        self.app = FakeApplication(self.browser)
        self.transport = Transport(browser=lambda: self.browser, application=lambda: self.app, defer_loads=defer,
                                   log=lambda *a: None)
        self.session = Session("synths", incremental=False)
        self.last = None
        self.tick()
        self.go("Device")
        self.song.view.select_device(self.wavetable)

    @property
    def pages(self):
        return self.transport.pages

    def go(self, mode):
        self.transport.apply(dict(action="page.mode", mode=mode), self.song)
        return self.tick()

    def tick(self):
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


def load_native(browser):
    """Make FakeBrowser.load_item put a fresh native synth where Live would: in place of the track's instrument."""
    original = browser.load_item

    def load_item(item):
        cls = getattr(item, "cls", None)
        if cls is None:
            return original(item)
        target = browser.song.view.selected_track
        fresh = FakeSynth(cls)
        current = next((i for i, d in enumerate(target.devices) if getattr(d, "type", 0) == 1), None)
        if browser.replace_instrument and current is not None:
            target.devices[current].canonical_parent = None
            target.devices[current] = fresh
        else:
            target.devices.append(fresh)
        fresh.canonical_parent = target
        browser.song.log.append(("load", item.name, target.name))
    browser.load_item = load_item


class IdentityTests(unittest.TestCase):
    def test_cache_evicts_oldest_without_losing_a_recently_revisited_device(self):
        control = SynthControl()
        devices = [FakeSynth() for _ in range(65)]
        ids = [control.instance_id(device) for device in devices[:64]]
        self.assertEqual(control.instance_id(devices[0]), ids[0])
        control.instance_id(devices[64])
        self.assertEqual(len(control.ids), 64)
        self.assertIs(control.by_id(ids[0]), devices[0])
        self.assertIsNone(control.by_id(ids[1]))

    def test_state_field_for_a_wavetable(self):
        rig = Rig()
        state = rig.tick()
        field = state["synth"]
        self.assertIsNone(state["pigments"])
        self.assertEqual((field["cls"], field["kind"], field["track"], field["position"]), ("InstrumentVector", "Wavetable", "Keys", 0))
        self.assertEqual(field["count"], 12)
        self.assertEqual(field["names"][:3], ["Device On", "Osc 1 Pos", "Osc 1 Transp"])
        self.assertEqual(field["props"], {"filter_routing": 0, "mono_poly": 1, "poly_voices": 6, "unison_voice_count": 2})
        self.assertFalse(field["nested"])
        self.assertIsInstance(field["id"], int)

    def test_names_are_full_and_dropped_once_the_host_knows_the_layout(self):
        rig = Rig()
        big = FakeSynth("Operator", operator_names())
        big.parameters[7].original_name = big.parameters[7].name = "N" * 90
        rig.keys.devices[0] = big
        big.canonical_parent = rig.keys
        rig.song.view.select_device(big)
        field = rig.tick()["synth"]
        self.assertEqual((field["count"], len(field["names"])), (130, 130))
        self.assertEqual(len(field["names"][7]), 90)    # Never truncated: the host looks parameters up by name.
        self.assertLess(len(json.dumps(field).encode()), 65536)
        ok, _ = rig.cmd("synth.bind", scope="device", indices=[1, 2], title="Osc", knownLayout=field["layout"])
        self.assertTrue(ok)
        self.assertEqual(rig.tick()["synth"]["names"], [])

    def test_other_devices_and_pages_have_no_synth(self):
        rig = Rig()
        rig.song.view.select_device(rig.eq)
        self.assertIsNone(rig.tick()["synth"])
        rig.song.view.select_device(rig.wavetable)
        self.assertIsNotNone(rig.tick()["synth"])
        self.assertIsNone(rig.go("Mixer")["synth"])

    def test_instance_ids_are_distinct_and_never_reused(self):
        rig = Rig()
        first = rig.tick()["synth"]["id"]
        rig.song.view.select_device(rig.drift)
        rig.song.view.selected_track = rig.bass
        second = rig.tick()["synth"]["id"]
        self.assertNotEqual(first, second)
        self.assertIsNotNone(rig.pages.synth.by_id(first))
        rig.keys.devices.remove(rig.wavetable)
        rig.wavetable.parameters = property(lambda self: (_ for _ in ()).throw(RuntimeError("deleted")))
        type(rig.wavetable).parameters = property(lambda self: (_ for _ in ()).throw(RuntimeError("deleted")))
        try:
            self.assertIsNone(rig.pages.synth.by_id(first))
            ok, message = rig.cmd("synth.set", deviceId=first, values=[[1, 0.5]])
            self.assertFalse(ok)
            self.assertIn("isn't here", message)
        finally:
            del type(rig.wavetable).parameters


class RackTests(unittest.TestCase):
    def wrap(self, synth, chains=1, extra=False):
        devices = [synth] + ([FakeDevice("Utility")] if extra else [])
        built = [FakeChain("Chain", devices)] + [FakeChain("Other", [FakeDevice("Utility")]) for _ in range(chains - 1)]
        return FakeRack("Pad Rack", built)

    def test_single_chain_rack_is_edited_as_its_synth(self):
        synth = FakeSynth()
        rack = self.wrap(synth)
        loc = locate(rack)
        self.assertIs(loc.synth, synth)
        self.assertIs(loc.rack, rack)

    def test_mapped_or_crowded_racks_keep_their_macros(self):
        synth = FakeSynth()
        synth.parameters[3].is_enabled = False    # Driven by a Rack Macro.
        self.assertIsNone(wrapped(self.wrap(synth)))
        self.assertIsNone(locate(self.wrap(FakeSynth(), chains=2)))
        self.assertIsNone(locate(self.wrap(FakeSynth(), extra=True)))
        # Focused inside the Rack, the synth itself is still edited; its mapped knobs are reported.
        self.assertIs(locate(synth).synth, synth)

    def test_disabled_parameters_are_reported(self):
        rig = Rig()
        rig.wavetable.parameters[4].is_enabled = False
        self.assertEqual(rig.tick()["synth"]["disabled"], [4])


class BankAndValueTests(unittest.TestCase):
    def test_bound_bank_drives_the_device_page_and_watched_values_are_published(self):
        rig = Rig()
        ok, _ = rig.cmd("synth.bind", scope="device", indices=[3, 4, None, 5, None, None, None, None], title="Filter",
                        watch=[3, 5, 10])
        self.assertTrue(ok)
        state = rig.tick()
        page = state["page"]
        self.assertEqual(page["banks"], ["Filter"])
        self.assertEqual([r["label"] for r in page["rows"][:2]], ["Flt 1 Freq", "Flt 1 Res"])
        values = state["synthValues"]
        self.assertEqual([v[0] for v in values["values"]], [3, 5, 10])
        self.assertEqual(values["values"][1][2], "Highpass")
        self.assertEqual(state["synthOptions"]["options"]["p5"], ["Lowpass", "Highpass", "Bandpass"])
        self.assertEqual(state["synthOptions"]["options"]["filter_routing"], ["Serial", "Parallel", "Split"])

    def test_bank_is_dropped_when_the_device_changes(self):
        rig = Rig()
        rig.cmd("synth.bind", scope="device", indices=[3, 4], title="Filter")
        rig.song.view.select_device(rig.eq)
        rig.tick()
        self.assertNotIn("device", rig.pages.synth.banks)

    def test_sound_scope_binds_the_pads_instrument(self):
        rig = Rig()
        rig.go("Keys")
        field = rig.tick()["synth"]
        self.assertEqual(field["scope"], "sound")
        ok, _ = rig.cmd("synth.bind", scope="sound", indices=[1, 2], title="Main")
        self.assertTrue(ok)
        self.assertEqual(rig.tick()["sound"]["banks"][0], "Main")


class ReadWriteTests(unittest.TestCase):
    def test_reads_are_chunked_with_raw_values(self):
        rig = Rig()
        big = FakeSynth("Operator", operator_names())
        rig.keys.devices[0] = big
        big.canonical_parent = rig.keys
        rig.song.view.select_device(big)
        ident = rig.tick()["synth"]["id"]
        ok, _ = rig.cmd("synth.read", token=7, start=1, count=500, deviceId=ident)
        self.assertTrue(ok)
        read = rig.tick()["synthRead"]
        self.assertEqual((read["token"], read["start"], read["total"], len(read["values"])), (7, 1, 130, 128))
        rig.cmd("synth.read", token=8, start=129, count=128, deviceId=ident)
        self.assertEqual(len(rig.tick()["synthRead"]["values"]), 1)

    def test_raw_and_normalised_writes(self):
        rig = Rig()
        ident = rig.tick()["synth"]["id"]
        freq = rig.wavetable.parameters[3]
        rig.cmd("synth.set", deviceId=ident, values=[[3, 440.0]], raw=True)
        self.assertEqual(freq.value, 440.0)
        rig.cmd("synth.set", deviceId=ident, values=[[3, 0.5], [5, 1.0]])
        self.assertAlmostEqual(freq.value, 10010.0)
        self.assertEqual(rig.wavetable.parameters[5].value, 2.0)
        rig.cmd("synth.read", token=1, start=3, count=1, deviceId=ident)
        read = rig.tick()["synthRead"]
        self.assertEqual(read["raw"], [10010.0])
        self.assertAlmostEqual(read["values"][0], 0.5, places=5)

    def test_bulk_writes_are_one_undo_step_unless_blending(self):
        rig = Rig()
        ident = rig.tick()["synth"]["id"]
        rig.cmd("synth.set", deviceId=ident, values=[[1, 0.1], [2, 0.2]])
        self.assertEqual(len(rig.song.undo_stack), 1)
        rig.cmd("synth.set", deviceId=ident, values=[[1, 0.3], [2, 0.4]], undo=False)
        self.assertEqual(len(rig.song.undo_stack), 1)

    def test_device_on_and_mapped_parameters_are_left_alone(self):
        rig = Rig()
        ident = rig.tick()["synth"]["id"]
        rig.wavetable.parameters[2].is_enabled = False
        rig.cmd("synth.set", deviceId=ident, values=[[0, 0.0], [2, 0.9]])
        self.assertEqual((rig.wavetable.parameters[0].value, rig.wavetable.parameters[2].value), (1, 0.25))


class PropertyTests(unittest.TestCase):
    def test_properties_are_validated_against_their_choices(self):
        rig = Rig()
        ident = rig.tick()["synth"]["id"]
        self.assertTrue(rig.cmd("synth.prop", deviceId=ident, name="filter_routing", value=2)[0])
        self.assertEqual(rig.wavetable.filter_routing, 2)
        self.assertFalse(rig.cmd("synth.prop", deviceId=ident, name="filter_routing", value=3)[0])
        self.assertFalse(rig.cmd("synth.prop", deviceId=ident, name="volume", value=1)[0])
        self.assertEqual(rig.tick()["synth"]["props"]["filter_routing"], 2)

    def test_drift_lists_come_from_live(self):
        rig = Rig()
        rig.song.view.selected_track = rig.bass
        rig.song.view.select_device(rig.drift)
        rig.cmd("synth.bind", scope="device", indices=[1], title="Osc")
        options = rig.tick()["synthOptions"]["options"]
        self.assertEqual(options["voice_mode_index"], ["Poly", "Mono", "Stereo", "Unison"])
        ident = rig.last["synth"]["id"]
        self.assertTrue(rig.cmd("synth.prop", deviceId=ident, name="mod_matrix_source_1_index", value=3)[0])
        self.assertFalse(rig.cmd("synth.prop", deviceId=ident, name="mod_matrix_source_1_index", value=4)[0])

    def test_simpler_actions_need_a_sample(self):
        rig = Rig()
        simpler = FakeSynth("OriginalSimpler", ["Device On", "Volume"])
        simpler.sample = None
        rig.keys.devices[0] = simpler
        simpler.canonical_parent = rig.keys
        rig.song.view.select_device(simpler)
        ident = rig.tick()["synth"]["id"]
        ok, message = rig.cmd("synth.action", deviceId=ident, name="crop")
        self.assertFalse(ok)
        self.assertEqual(message, "Simpler has no sample")
        calls = []
        simpler.sample = SimpleNamespace(name="Kick", crop=lambda: calls.append("crop"))
        self.assertTrue(rig.cmd("synth.action", deviceId=ident, name="crop")[0])
        self.assertEqual(calls, ["crop"])
        self.assertFalse(rig.cmd("synth.action", deviceId=ident, name="delete")[0])
        self.assertEqual(rig.tick()["synth"]["sample"], "Kick")


class MatrixTests(unittest.TestCase):
    def test_add_set_and_report_routes(self):
        rig = Rig()
        rig.cmd("synth.bind", scope="device", indices=[1], title="Osc 1")
        ident = rig.tick()["synth"]["id"]
        ok, _ = rig.cmd("synth.matrix", deviceId=ident, op="add", param=1, source=3, amount=0.5)
        self.assertTrue(ok)
        matrix = rig.tick()["synthMatrix"]
        self.assertEqual(matrix["rows"], [["Osc 1 Pos", [[3, 0.5]]]])
        self.assertEqual(matrix["sources"][3], "LFO 1")
        rig.cmd("synth.matrix", deviceId=ident, op="set", row=0, source=3, amount=-2)
        self.assertEqual(rig.tick()["synthMatrix"]["rows"], [["Osc 1 Pos", [[3, -1.0]]]])
        # Amounts changed in Live's own window are picked up on the reconcile tick.
        rig.wavetable.amounts[(0, 5)] = 0.25
        self.assertEqual(rig.tick()["synthMatrix"]["rows"][0][1], [[3, -1.0], [5, 0.25]])

    def test_unmodulatable_and_bad_edits_are_refused(self):
        rig = Rig()
        ident = rig.tick()["synth"]["id"]
        ok, message = rig.cmd("synth.matrix", deviceId=ident, op="add", param=11, source=0, amount=0.5)
        self.assertFalse(ok)
        self.assertIn("can't be modulated", message)
        self.assertFalse(rig.cmd("synth.matrix", deviceId=ident, op="add", param=1, source=99, amount=0.5)[0])
        self.assertFalse(rig.cmd("synth.matrix", deviceId=ident, op="set", row=4, source=0, amount=0.5)[0])


class InsertTests(unittest.TestCase):
    def settle(self, rig, at=10.0):
        with patch("MK3Live.browser.time.monotonic", return_value=at):
            return rig.pages.places.tick_pending_load(rig.song)

    def test_fresh_synth_replaces_the_instrument_in_its_place(self):
        rig = Rig(defer=True)
        load_native(rig.browser)
        rig.browser.replace_instrument = True
        ok, message = rig.cmd("synth.insert", cls="Drift", token=4)
        self.assertTrue(ok, message)
        self.assertEqual(rig.tick()["synthLoad"]["status"], "pending")
        self.settle(rig)
        load = rig.tick()["synthLoad"]
        self.assertEqual((load["token"], load["status"]), (4, "done"), load)
        self.assertEqual([d.class_name for d in rig.keys.devices], ["Drift", "Eq8"])
        self.assertIsNotNone(rig.pages.synth.by_id(load["id"]))

    def test_same_class_replacement_is_seen_through_the_live_pointer(self):
        rig = Rig(defer=True)
        load_native(rig.browser)
        rig.browser.replace_instrument = True
        rig.cmd("synth.insert", cls="InstrumentVector", token=5)
        self.settle(rig)
        load = rig.tick()["synthLoad"]
        self.assertEqual(load["status"], "done", load)
        self.assertIsNot(rig.keys.devices[0], rig.wavetable)

    def test_fresh_synth_on_an_empty_track(self):
        rig = Rig(defer=True)
        load_native(rig.browser)
        empty = FakeTrack("Empty", [])
        empty.canonical_parent = rig.song
        rig.song.tracks.append(empty)
        rig.song.view.selected_track = empty
        self.assertTrue(rig.cmd("synth.insert", cls="InstrumentVector", token=6)[0])
        self.settle(rig)
        load = rig.tick()["synthLoad"]
        self.assertEqual(load["status"], "done", load)
        self.assertEqual([d.class_name for d in empty.devices], ["InstrumentVector"])
        self.assertIsNotNone(load["id"])

    def test_refusals(self):
        rig = Rig(defer=True)
        load_native(rig.browser)
        self.assertFalse(rig.cmd("synth.insert", cls="Pigments", token=1)[0])
        rig.keys.has_midi_input = False
        ok, message = rig.cmd("synth.insert", cls="Drift", token=1)
        self.assertEqual((ok, message), (False, "Select an unfrozen MIDI track"))
        rig.keys.has_midi_input = True
        rig.browser.instruments.children = []
        self.assertEqual(rig.cmd("synth.insert", cls="Drift", token=1), (False, "Live's browser has no Drift"))
        self.assertIsNone(rig.pages.synth.inflight)


class FingerprintTests(unittest.TestCase):
    def test_live_pointer_tells_same_named_devices_apart(self):
        a, b = FakeSynth(), FakeSynth()
        self.assertEqual(a.name, b.name)
        self.assertNotEqual(Places._fingerprint(a), Places._fingerprint(b))


if __name__ == "__main__":
    unittest.main()
