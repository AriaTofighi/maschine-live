from types import SimpleNamespace as Obj
import unittest
from virtual_live import Parameter, Song, Transport, track
from MK3Live.banks import device_banks, param_bipolar, param_norm
from MK3Live.pages import Pages


def mk_param(name, lo=0.0, hi=1.0, value=0.5, quantized=False):
    p = Parameter()
    p.name = name
    p.original_name = name
    p.min = lo
    p.max = hi
    p.value = value
    p.is_enabled = True
    p.is_quantized = quantized
    return p


class BankAndSongwritingTests(unittest.TestCase):
    def test_native_synth_banks_and_bipolar_norm(self):
        params = [
            mk_param("Device On", 0, 1, 1, True),
            mk_param("LP Freq", 20, 20000, 10010),
            mk_param("LP Reso", 0, 1, 0.25),
            mk_param("Osc 1 Wave", 0, 6, 2, True),
            mk_param("Osc 2 Detune", -1, 1, 0.0),
            mk_param("Env 1 Attack", 0, 1, 0.1),
        ]
        drift = Obj(name="Drift", class_name="Drift", parameters=params, can_have_chains=False)
        banks = device_banks(drift)
        self.assertGreaterEqual(len(banks), 2)
        self.assertEqual(banks[0][0], "Main")
        self.assertEqual(banks[0][1][0].name, "Osc 1 Wave")
        self.assertEqual(banks[0][1][2].name, "LP Freq")
        self.assertAlmostEqual(param_norm(params[1]), 0.5, places=3)
        self.assertTrue(param_bipolar(params[4]))
        self.assertFalse(param_bipolar(params[2]))

    def test_pigments_direct_45_param_nks_and_renamed_macros(self):
        # Exact 45-param Pigments 7.0.1 layout with custom per-preset macro names and duplicate "Fine" names
        nks_names = [
            "Timbre", "Time", "Unstable", "FX",
            "F1 Cutoff", "F1 Resonance", "Env VCA Attack", "Env VCA Release",
            "Voice Send Level", "Master Volume", "Filter Routing", "Voice Pan",
            "F1 Volume", "F1 Pan", "F2 Cutoff", "F2 Resonance", "F2 Volume", "F2 Pan",
            "Engine 1 Volume", "Engine1 Filter Mix", "Fine", "Engine 2 Volume", "Engine2 Filter Mix", "Fine",
            "Env VCA Decay", "Env VCA Sustain", "Env 2 Attack", "Env 2 Decay", "Env 2 Sustain", "Env 2 Release",
            "FX A1 Dry/Wet", "FX A2 Dry/Wet", "FX A3 Dry/Wet", "Bus A Volume",
            "FX B1 Dry/Wet", "FX B2 Dry/Wet", "FX B3 Dry/Wet", "Bus B Volume",
            "FX AUX1 Dry/Wet", "FX AUX2 Dry/Wet", "FX AUX3 Dry/Wet",
            "Glide", "Bend Up", "Bend Down", "Master Tune",
        ]
        pig_params = [mk_param("Device On")] + [mk_param(n) for n in nks_names]
        pig = Obj(name="Cave Oasis", class_display_name="Pigments", class_name="PluginDevice",
                  parameters=pig_params, can_have_chains=False)
        rack = Obj(name="Cave Oasis", class_name="InstrumentGroupDevice",
                   parameters=[mk_param("Device On")] + [mk_param("Macro %d" % i) for i in range(1, 9)],
                   can_have_chains=True, visible_macro_count=8, chains=[Obj(devices=[pig])])
        for dev in (pig, rack):
            banks = device_banks(dev)
            self.assertEqual([b[0] for b in banks], ["Main", "Filters", "Engines", "Envs", "FX A/B", "Aux/Pitch"])
            self.assertEqual([p.name for p in banks[0][1]], [
                "Timbre", "Time", "Unstable", "FX",
                "F1 Cutoff", "F1 Resonance", "Env VCA Attack", "Env VCA Release",
            ])
            # Verify Engine1 Filter Mix, Engine2 Filter Mix, Master Volume, and distinct Eng1/Eng2 Fine params!
            engines = banks[2][1]
            self.assertEqual(engines[1].name, "Engine1 Filter Mix")
            self.assertIs(engines[2], pig_params[21])
            self.assertEqual(engines[5].name, "Engine2 Filter Mix")
            self.assertIs(engines[6], pig_params[24])
            self.assertIsNot(engines[2], engines[6])
            self.assertEqual(engines[7].name, "Master Volume")
            # Verify FX AUX1/2/3 and Voice Send Level
            aux = banks[5][1]
            self.assertEqual([p.name for p in aux[:4]], [
                "FX AUX1 Dry/Wet", "FX AUX2 Dry/Wet", "FX AUX3 Dry/Wet", "Voice Send Level"
            ])

    def test_legacy_mapped_pigments_rack_falls_back_to_rack_macros(self):
        macros = [mk_param("Device On")] + [mk_param(n) for n in ("Timbre", "Motion", "Space", "Drive", "F1 Cutoff", "F1 Resonance", "Attack", "Release")]
        pig_params = [mk_param("Device On")] + [mk_param(n) for n in (
            "Macro 1", "Macro 2", "Macro 3", "Macro 4",
            "Filter 1 Cutoff", "Filter 1 Resonance", "Filter 1 Volume", "Filter 1 Pan",
            "Engine 1 Volume", "Env VCA Attack", "FX A1 Dry/Wet", "Glide",
        )]
        # Mapped Rack Macros disable Pigments' own Macro 1-4 parameters
        for p in pig_params[1:5]:
            p.is_enabled = False
        pig = Obj(name="Pigments", class_name="PluginDevice", parameters=pig_params, can_have_chains=False)
        rack = Obj(name="MK3 Pigments", class_name="InstrumentGroupDevice", parameters=macros,
                   can_have_chains=True, visible_macro_count=8, chains=[Obj(devices=[pig])])
        banks = device_banks(rack)
        names = [b[0] for b in banks]
        self.assertEqual(names[0], "Macros")
        self.assertIn("Filters", names)
        self.assertIn("Engines", names)
        self.assertIn("Envs", names)
        self.assertIn("FX A/B", names)
        self.assertIn("Aux/Pitch", names)
        self.assertEqual(banks[0][1][0].name, "Timbre")

    def test_unconfigured_pigments_shows_default_config_hint(self):
        pages = Pages()
        pig = Obj(name="Pigments", class_name="PluginDevice", parameters=[mk_param("Device On")], can_have_chains=False)
        t1 = track("Lead")
        t1.devices = [pig]
        t1.view = Obj(selected_device=pig)
        song = Obj(visible_tracks=[t1], return_tracks=[], master_track=track("Master"),
                   scenes=[], view=Obj(selected_track=t1))
        pages.apply(dict(action="page.mode", mode="Device"), song)
        snap = pages.snapshot(song)
        self.assertIn("Save as Default Config", snap["footer"])

    def test_incremental_delta_no_keyerror_when_switching_chords_to_device(self):
        import queue, threading
        t1 = track("Lead")
        t1.devices = []
        t1.view = Obj(selected_device=None)
        song = Song()
        song.tracks = [t1]
        song.visible_tracks = [t1]
        song.return_tracks = []
        song.master_track = track("Master")
        song.scenes = []
        song.root_note = 0
        song.scale_mode = False
        song.view = Obj(selected_track=t1)

        replies = []
        class FakeSession:
            incremental = True
            closed = threading.Event()
            resync = threading.Event()
            commands = queue.Queue()
            def reply(self, kind, **fields):
                replies.append((kind, fields))
            def put_meter(self, *args):
                pass
            def close(self):
                self.closed.set()

        sess = FakeSession()
        tr = Transport()
        # Tick 1: Drum snapshot
        tr.tick(sess, song)
        # Tick 2: Switch to Chords (pad_mode becomes Chords)
        sess.commands.put((0.0, dict(id=1, action="page.mode", mode="Chords")))
        tr.tick(sess, song)
        # Tick 3: Switch screen to Device while pad_mode stays Chords -> previously raised KeyError('padNotes')!
        sess.commands.put((0.0, dict(id=2, action="page.mode", mode="Device")))
        tr.tick(sess, song)
        # Tick 4: Switch to Keys then Mixer
        sess.commands.put((0.0, dict(id=3, action="page.mode", mode="Keys")))
        tr.tick(sess, song)
        sess.commands.put((0.0, dict(id=4, action="page.mode", mode="Mixer")))
        tr.tick(sess, song)
        self.assertFalse(sess.closed.is_set())
        deltas = [f for k, f in replies if k == "delta"]
        self.assertTrue(any("padChords" in d["changes"] for d in deltas))
        self.assertTrue(any("padNotes" in d["changes"] for d in deltas))
        # The faceplate names what the pads play on the other page too.
        labels = [d["changes"]["padLabels"] for d in deltas if d["changes"].get("padLabels")]
        self.assertTrue(labels)
        self.assertTrue(all(len(names) == 16 and all(isinstance(n, str) for n in names) for names in labels))

    def test_pigments_default_appc_schema_and_45_params(self):
        import importlib.util
        from pathlib import Path
        script_path = Path(__file__).resolve().parents[1] / "scripts/export-pigments-racks.py"
        spec = importlib.util.spec_from_file_location("export_pigments_racks", script_path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
        doc = mod.build_pigments_default_appc()
        self.assertEqual(doc["id"], "application/vnd.ableton.plugin-configuration")
        self.assertEqual(doc["version"], "1.0")
        self.assertEqual(doc["device-id"], "device:vst3:instr:41727475-4156-4953-4b61-743150726f63?n=Pigments")
        params = doc["groups"][0]["parameters"]
        self.assertEqual(len(params), 61)
        self.assertEqual(params[0], {"name": "Macro 1", "id": 1, "x-slot": 0, "y-slot": 0})
        self.assertEqual(params[3], {"name": "Macro 4", "id": 4, "x-slot": 0, "y-slot": 3})
        self.assertEqual(params[4], {"name": "F1 Cutoff", "id": 165, "x-slot": 1, "y-slot": 0})
        self.assertEqual(params[44], {"name": "Master Tune", "id": 918, "x-slot": 11, "y-slot": 0})
        self.assertEqual(params[45], {"name": "F1 Level", "id": 1074, "x-slot": 11, "y-slot": 1})
        self.assertEqual(params[46], {"name": "F1 FM Amount", "id": 179, "x-slot": 11, "y-slot": 2})
        self.assertEqual(params[60], {"name": "F2 Morph", "id": 194, "x-slot": 15, "y-slot": 0})
        # Verify all 8 Pigments banks resolve when all 61 params are exposed
        pig_params = [mk_param("Device On")] + [mk_param(p["name"]) for p in params]
        pig = Obj(name="Pigments", class_name="PluginDevice", parameters=pig_params, can_have_chains=False)
        banks = device_banks(pig)
        self.assertEqual([b[0] for b in banks], [
            "Main", "Filters", "Engines", "Envs", "FX A/B", "Aux/Pitch", "F1 Modes", "F2 / Extra"
        ])
        self.assertEqual([p.name for p in banks[6][1][:4]], ["F1 Level", "F1 FM Amount", "F1 Vactrol Time", "F1 Drive"])
        self.assertEqual([p.name for p in banks[7][1][:4]], ["F1 Feedback", "F1 Spread", "F2 Level", "F2 FM Amount"])
    def test_device_lock_rack_drill_in_and_bank_jump(self):
        pages = Pages()
        inner_params = [mk_param("Device On"), mk_param("LP Freq"), mk_param("LP Reso")]
        drift = Obj(name="Drift", class_name="Drift", parameters=inner_params, can_have_chains=False)
        rack = Obj(name="Synth Rack", class_name="InstrumentGroupDevice",
                   parameters=[mk_param("Device On"), mk_param("Macro 1")],
                   can_have_chains=True, visible_macro_count=1, chains=[Obj(devices=[drift])])
        t1 = track("Lead")
        t1.devices = [rack]
        t1.view = Obj(selected_device=rack)
        t2 = track("Bass")
        t2.devices = []
        t2.view = Obj(selected_device=None)
        song = Obj(visible_tracks=[t1, t2], return_tracks=[], master_track=track("Master"),
                   scenes=[], view=Obj(selected_track=t1, select_device=lambda d: setattr(t1.view, "selected_device", d)))

        pages.apply(dict(action="page.mode", mode="Device"), song)
        snap = pages.snapshot(song)
        self.assertEqual(snap["title"], "Synth Rack")
        # Drill into rack via push
        self.assertTrue(pages.apply(dict(action="page.push", generation=snap["generation"]), song))
        snap2 = pages.snapshot(song)
        self.assertEqual(snap2["title"], "Drift")
        self.assertTrue(snap2["inRack"])
        # Lock Drift and switch tracks
        self.assertTrue(pages.toggle_device_lock(song))
        song.view.selected_track = t2
        snap3 = pages.snapshot(song)
        self.assertEqual(snap3["title"], "Drift")
        self.assertTrue(snap3["deviceLocked"])
        # Jump bank via soft button 1
        self.assertTrue(pages.apply(dict(action="page.soft", index=1, generation=snap3["generation"]), song))
        self.assertEqual(pages.device_bank, 1)

    def test_chords_and_decoupled_pad_mode(self):
        t1 = track("Keys")
        t1.devices = []
        t1.view = Obj(selected_device=None)
        song = Song()
        song.tracks = [t1]
        song.visible_tracks = [t1]
        song.return_tracks = []
        song.master_track = track("Master")
        song.scenes = []
        song.root_note = 0
        song.scale_mode = False
        song.view = Obj(selected_track=t1)
        tr = Transport()
        tr.apply(dict(action="page.mode", mode="Chords"), song)
        snap = tr.pages.snapshot(song)
        self.assertEqual(snap["mode"], "Chords")
        self.assertEqual(len(snap["chords"]), 16)
        self.assertEqual(snap["chords"][12], [36, 40, 43])  # C Major triad on bottom-left pad
        # Switch screen to Device; pad_mode must remain Chords!
        tr.apply(dict(action="page.mode", mode="Device"), song)
        self.assertEqual(tr.pages.mode, "Device")
        self.assertEqual(tr.pages.pad_mode, "Chords")

    def test_songwriting_global_actions(self):
        captured = []
        quantized = []
        duped = []
        clip = Obj(is_midi_clip=True, duplicate_loop=lambda: duped.append(True),
                   quantize=lambda g, a: quantized.append((g, a)))
        slot = Obj(has_clip=True, clip=clip)
        t1 = Obj(name="Drums", color=0xFF0000, mute=False, solo=False, arm=False,
                 can_be_armed=True, has_midi_input=True, is_frozen=False,
                 mixer_device=Obj(volume=mk_param("Vol"), panning=mk_param("Pan", -1, 1, 0), sends=[]),
                 clip_slots=[slot], devices=[], view=Obj(selected_device=None))
        t2 = Obj(name="Bass", color=0x00FF00, mute=False, solo=False, arm=False,
                 can_be_armed=True, has_midi_input=True, is_frozen=False,
                 mixer_device=Obj(volume=mk_param("Vol"), panning=mk_param("Pan", -1, 1, 0), sends=[]),
                 clip_slots=[], devices=[], view=Obj(selected_device=None))
        song = Obj(
            is_playing=False, tempo=120.0, swing_amount=0.2, metronome=False,
            session_automation_record=False, session_record=False, loop=False,
            current_song_time=12.0, loop_start=0.0,
            visible_tracks=[t1, t2], tracks=[t1, t2], return_tracks=[], master_track=track("Master"),
            scenes=[], view=Obj(selected_track=t1, highlighted_clip_slot=slot),
            capture_midi=lambda: captured.append(True),
        )
        tr = Transport()
        self.assertTrue(tr.apply(dict(action="track.select", index=1, autoArm=True), song))
        self.assertIs(song.view.selected_track, t2)
        self.assertTrue(t2.arm)
        self.assertFalse(t1.arm)
        self.assertTrue(tr.apply(dict(action="track.mute", index=0), song))
        self.assertTrue(t1.mute)
        self.assertTrue(tr.apply(dict(action="transport.capture"), song))
        self.assertEqual(captured, [True])
        self.assertTrue(tr.apply(dict(action="transport.metronome"), song))
        self.assertTrue(song.metronome)
        self.assertTrue(tr.apply(dict(action="transport.auto_arm"), song))
        self.assertTrue(song.session_automation_record)
        self.assertTrue(tr.apply(dict(action="transport.tempo_nudge", delta=2, fine=False), song))
        self.assertEqual(song.tempo, 122.0)
        self.assertTrue(tr.apply(dict(action="transport.tempo_nudge", delta=-5, fine=True), song))
        self.assertEqual(song.tempo, 121.5)
        self.assertTrue(tr.apply(dict(action="clip.duplicate"), song))
        self.assertEqual(duped, [True])
        self.assertTrue(tr.apply(dict(action="clip.quantize", amount=0.5), song))
        self.assertEqual(quantized, [(5, 0.5)])

    def test_live12_parameter_slot_description_does_not_crash_device_banks(self):
        from MK3Live.banks import _resolve_banks

        class SlotDesc:
            def __init__(self, default_parameter_name=None):
                self.default_parameter_name = default_parameter_name

        params = [mk_param("Device On"), mk_param("Osc 1 Pos"), mk_param("Filter 1 Freq")]
        wt = Obj(name="Wavetable", class_name="InstrumentVector", parameters=params, can_have_chains=False)
        defs = {
            "InstrumentVector": [
                ("Main", (SlotDesc("Osc 1 Pos"), SlotDesc("Filter 1 Freq"), SlotDesc(None), "Device On")),
            ]
        }
        banks = _resolve_banks(wt, defs)
        self.assertEqual(len(banks), 1)
        self.assertEqual(banks[0][0], "Main")
        self.assertIs(banks[0][1][0], params[1])
        self.assertIs(banks[0][1][1], params[2])
        self.assertIsNone(banks[0][1][2])
        self.assertIs(banks[0][1][3], params[0])
