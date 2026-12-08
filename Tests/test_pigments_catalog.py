"""Checks mac/PigmentsKit/Resources/catalog.json (offline; only reads the checked-in file).

Regenerate the file with scripts/build-pigments-catalog.py when Pigments is updated.
"""
import collections
import json
import os
import re
import unittest

CATALOG = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                       "mac", "PigmentsKit", "Resources", "catalog.json")

PRESETS = "/Library/Arturia/Pigments/Third Party/Native Instruments/presets"
OBSERVED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "data", "pigments-observed-destinations.json")
SECTION_IDS = (["engine1", "engine2", "utility", "filter1", "filter2", "routing", "envAmp", "env2", "env3",
                "lfo1", "lfo2", "lfo3", "func1", "func2", "func3", "rand1", "rand2", "rand3", "comb1", "comb2", "comb3",
                "fxA1", "fxA2", "fxA3", "fxB1", "fxB2", "fxB3", "fxAux1", "fxAux2", "fxAux3", "arp", "global"])
GROUPS = {"Synth": SECTION_IDS[:6], "Modulators": SECTION_IDS[6:21], "FX": SECTION_IDS[21:30], "Global": SECTION_IDS[30:]}
# Sections whose parameters depend on a module type, and the enum that lists it.
TYPE_SLOTS = {"engine1": "engineTypes", "engine2": "engineTypes", "filter1": "filterTypes", "filter2": "filterTypes",
              "rand1": "randomTypes", "rand2": "randomTypes", "rand3": "randomTypes"}
TYPE_SLOTS.update({s: "fxTypes" for s in SECTION_IDS if s.startswith("fx")})
# Writable parameters deliberately left without a section (see build-pigments-catalog.py).
UNSECTIONED_WRITABLE = [re.compile(r"^Engine[12]_SampleGranularOsc_Slot[1-6]_(Transpose|Fine|Pan|LoopInRelease)$")]
FX_SLOT = {"fxA1": 1, "fxA2": 2, "fxA3": 3, "fxB1": 4, "fxB2": 5, "fxB3": 6, "fxAux1": 7, "fxAux2": 8, "fxAux3": 9}


def load():
    with open(CATALOG, encoding="utf8") as f:
        catalog = json.load(f)
    for p in catalog["params"]:
        for k in ("key", "section", "subpage", "order", "priority", "requires"):
            p.setdefault(k, None)
        p.setdefault("writable", True)
    for d in catalog["modDestinations"]:
        d.setdefault("paramId", None)
    return catalog


class CatalogTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cat = load()
        cls.params = cls.cat["params"]
        cls.by_id = {p["id"]: p for p in cls.params}

    # ---- schema -------------------------------------------------------------------------------------------------
    def test_top_level_schema(self):
        c = self.cat
        for k in ("pigmentsVersion", "sections", "enums", "modSources", "modDestinations", "params"):
            self.assertIn(k, c)
        self.assertRegex(c["pigmentsVersion"], r"^\d+\.\d+\.\d+\.\d+$")
        for k in ("engineTypes", "filterTypes", "fxTypes"):
            self.assertTrue(c["enums"][k], k)
            for e in c["enums"][k]:
                self.assertEqual(set(e), {"name", "value"})
                self.assertIsInstance(e["name"], str)
                self.assertTrue(0.0 <= e["value"] <= 1.0)
        for s in c["modSources"]:
            self.assertEqual(set(s), {"token", "label", "color"})
        for d in c["modDestinations"]:
            self.assertTrue({"token", "label", "paramId"} <= set(d) <= {"token", "label", "paramId", "paramIdByType"}, d)
            self.assertTrue(d["paramId"] is None or isinstance(d["paramId"], int))

    def test_param_schema(self):
        keys = {"id", "name", "key", "writable", "section", "subpage", "order", "priority", "requires"}
        for p in self.params:
            self.assertEqual(set(p), keys, p)
            self.assertIsInstance(p["id"], int)
            self.assertIsInstance(p["name"], str)
            self.assertIsInstance(p["writable"], bool)
            self.assertTrue(p["key"] is None or isinstance(p["key"], str))
            if p["requires"] is not None:
                self.assertEqual(set(p["requires"]), {"slot", "types"}, p)
                self.assertTrue(p["requires"]["types"])
        self.assertEqual(len({p["id"] for p in self.params}), len(self.params), "duplicate ids")
        self.assertEqual(len({p["key"] for p in self.params if p["key"]}), len([p for p in self.params if p["key"]]),
                         "duplicate archive keys")

    def test_parameter_count_matches_au_dump(self):
        # AU dump of Pigments 7.0.1.6772: 2,301 parameters (2,064 + 237 by unit; IDs 0..2316 with gaps).
        self.assertEqual(len(self.params), 2301)
        self.assertEqual(max(p["id"] for p in self.params), 2316)

    # ---- sections -----------------------------------------------------------------------------------------------
    def test_section_ids_order_and_groups(self):
        secs = self.cat["sections"]
        self.assertEqual([s["id"] for s in secs], SECTION_IDS)
        for group, ids in GROUPS.items():
            self.assertEqual([s["id"] for s in secs if s["group"] == group], ids, group)
        for s in secs:
            self.assertEqual(set(s), {"id", "title", "group"})
            self.assertTrue(s["title"])

    def test_subpage_titles_are_short(self):
        for p in self.params:
            if p["subpage"] is not None:
                self.assertLessEqual(len(p["subpage"]), 10, p["subpage"])

    def test_sectioned_params_are_complete(self):
        for p in self.params:
            if p["section"] is None:
                self.assertIsNone(p["subpage"], p)
                self.assertIsNone(p["order"], p)
                self.assertIsNone(p["priority"], p)
                self.assertIsNone(p["requires"], p)
            else:
                self.assertIn(p["section"], SECTION_IDS, p)
                self.assertTrue(p["subpage"], p)
                self.assertIn(p["order"], range(8), p)
                self.assertIsInstance(p["priority"], int, p)
                self.assertGreaterEqual(p["priority"], 0, p)

    def test_non_writable_have_no_section(self):
        nw = [p for p in self.params if not p["writable"]]
        self.assertGreaterEqual(len(nw), 61)  # 29 controller params, 13 meters/controls, REMOVED/Unused ones
        for p in nw:
            self.assertIsNone(p["section"], p)
        names = {p["name"] for p in nw}
        for n in ("Pitch Bend", "Hold", "VST3_CtrlAllNotesOff", "Mod Wheel", "Select Preset", "HardwareDisplayControl1",
                  "Wavetable 1 Coarse (REMOVED)", "FX A1 Compressor OutGainReduction"):
            self.assertIn(n, names)
        for p in nw:
            if p["key"] is None:  # the 29 hardware-controller parameters come from the AU dump only
                self.assertGreaterEqual(p["id"], 2288)

    def test_every_writable_param_has_a_section(self):
        missing = [p for p in self.params if p["writable"] and p["section"] is None
                   and not any(r.match(p["key"]) for r in UNSECTIONED_WRITABLE)]
        self.assertEqual(missing, [])
        # the exceptions are exactly the 48 multi-sample slot detail parameters
        excepted = [p for p in self.params if p["writable"] and p["section"] is None]
        self.assertEqual(len(excepted), 48)
        for key in ("Engine1_SampleGranularOsc_Slot1_Gain", "Engine2_SampleGranularOsc_Slot6_Gain"):
            self.assertTrue(next(p for p in self.params if p["key"] == key)["section"])

    def test_writable_count(self):
        writable = [p for p in self.params if p["writable"]]
        self.assertEqual(len(writable), 2240)
        self.assertEqual(len([p for p in writable if p["section"]]), 2192)

    # ---- requires / structure -----------------------------------------------------------------------------------
    def test_requires_reference_valid_slots_and_types(self):
        enum_names = {k: {e["name"] for e in v} for k, v in self.cat["enums"].items() if isinstance(v, list)}
        for p in self.params:
            r = p["requires"]
            if r is None:
                continue
            self.assertEqual(r["slot"], p["section"], p)  # a section only ever depends on its own slot
            self.assertIn(r["slot"], TYPE_SLOTS, p)
            self.assertLessEqual(set(r["types"]), enum_names[TYPE_SLOTS[r["slot"]]], p)

    def test_every_type_combination_fits_7_pages_of_8(self):
        enums = {k: [e["name"] for e in v] for k, v in self.cat["enums"].items() if isinstance(v, list)}
        by_section = collections.defaultdict(list)
        for p in self.params:
            if p["section"]:
                by_section[p["section"]].append(p)
        combos = 0
        for sec in SECTION_IDS:
            ps = by_section[sec]
            self.assertTrue(ps, sec)
            types = enums[TYPE_SLOTS[sec]] if sec in TYPE_SLOTS else [None]
            for t in types:
                active = [p for p in ps if p["requires"] is None or t in p["requires"]["types"]]
                pages = collections.defaultdict(list)
                for p in active:
                    pages[p["subpage"]].append(p["order"])
                combos += 1
                self.assertLessEqual(len(pages), 7, "%s/%s has %d sub-pages" % (sec, t, len(pages)))
                for title, orders in pages.items():
                    self.assertLessEqual(len(orders), 8, (sec, t, title))
                    self.assertEqual(len(orders), len(set(orders)), "duplicate (section, subpage, order) in %s/%s/%s" % (sec, t, title))
        self.assertGreaterEqual(combos, 32 + 3 * 5 + 2 * 5 + 2 * 16 + 9 * 24 - 40)

    def test_each_type_specific_param_is_reachable(self):
        enums = {k: [e["name"] for e in v] for k, v in self.cat["enums"].items() if isinstance(v, list)}
        for p in self.params:
            if p["requires"]:
                universe = enums[TYPE_SLOTS[p["requires"]["slot"]]]
                self.assertTrue(set(p["requires"]["types"]) & set(universe), p)

    def test_no_empty_type_menu_except_none(self):
        # Every non-"None" FX type, every engine type and every random type shows at least one specific parameter.
        enums = {k: [e["name"] for e in v] for k, v in self.cat["enums"].items() if isinstance(v, list)}
        for sec, enum in TYPE_SLOTS.items():
            for t in enums[enum]:
                if t in ("None", "Voice Modulator", "Matrix 12", "Jup-8", "MS-20"):
                    continue
                specific = [p for p in self.params if p["section"] == sec and p["requires"] and t in p["requires"]["types"]]
                self.assertTrue(specific, (sec, t))

    def test_priorities(self):
        by_key = {p["key"]: p for p in self.params if p["key"]}
        for i in range(1, 5):
            self.assertLessEqual(by_key["Macro%d" % i]["priority"], 4)
        for k in ("MasterVolume", "Master Tune", "Glide", "Legato", "BendUp", "BendDown"):
            self.assertLessEqual(by_key[k]["priority"], 9, k)
        for k in ("Filter1_Cutoff", "Filter1_Resonance", "Engine1_WTOsc_FrameIndex", "Engine1_Coarse"):
            self.assertTrue(10 <= by_key[k]["priority"] <= 29, k)
        for k in ("Env1_Attack", "Env1_Release", "Env2_Decay"):
            self.assertTrue(30 <= by_key[k]["priority"] <= 39, k)
        self.assertGreater(by_key["FX1_Dattorro_Decay"]["priority"], by_key["Env3_Release"]["priority"])

    def test_global_macros(self):
        macros = [p for p in self.params if p["section"] == "global" and p["subpage"] == "Macros"]
        self.assertEqual([p["name"] for p in sorted(macros, key=lambda p: p["order"])][:4],
                         ["Macro 1", "Macro 2", "Macro 3", "Macro 4"])

    # ---- IDs and names ------------------------------------------------------------------------------------------
    def test_known_ids(self):
        want = {0: ("Master Volume", "MasterVolume"), 1: ("Macro 1", "Macro1"), 165: ("F1 Cutoff", "Filter1_Cutoff"),
                166: ("F1 Resonance", "Filter1_Resonance"), 85: ("Wavetable 1 Position", "Engine1_WTOsc_FrameIndex"),
                200: ("Filter Routing", "Filter_Routing"), 205: ("FX A1 Dry/Wet", "FX1_Dry_Wet"),
                439: ("FX B1 Dry/Wet", "FX4_Dry_Wet"), 673: ("FX AUX1 Dry/Wet", "FX7_Dry_Wet"),
                1181: ("Fine", "Engine1_Fine"), 1233: ("Fine", "Engine2_Fine"), 5: ("Env VCA Attack", "Env1_Attack"),
                1982: ("Modal 1 Friction Volume", "Engine1_ModalEngine_NoiseExciter_Volume"),
                2022: ("Modal 2 Collision Volume", "Engine2_ModalEngine_CollisionExciter_Volume")}
        for pid, (name, key) in want.items():
            p = self.by_id[pid]
            self.assertEqual((p["name"], p["key"]), (name, key), pid)

    def test_duplicate_display_names_are_distinct_ids_in_distinct_places(self):
        by_name = collections.defaultdict(list)
        for p in self.params:
            if p["section"]:
                by_name[p["name"]].append(p)
        for name in ("Coarse", "Fine"):
            self.assertEqual(sorted(p["section"] for p in by_name[name]), ["engine1", "engine2"], name)
        for name in ("Unsync Rate", "Sync Rate"):
            self.assertGreaterEqual(len(by_name[name]), 3)
            self.assertEqual(len({p["id"] for p in by_name[name]}), len(by_name[name]))
            sections = [p["section"] for p in by_name[name] if p["section"].startswith("rand")]
            self.assertEqual(sorted(sections), ["rand1", "rand2", "rand3"], name)

    def test_fx_slot_numbering(self):
        # FX slot k is FX<k>_ in archive keys; the section order A1 A2 A3 B1 B2 B3 Aux1 Aux2 Aux3 is k = 1..9.
        for p in self.params:
            if p["section"] in FX_SLOT and p["key"].startswith("FX"):
                self.assertTrue(p["key"].startswith("FX%d_" % FX_SLOT[p["section"]]), p)
        label = {1: "FX A1", 4: "FX B1", 7: "FX AUX1", 9: "FX AUX3"}
        for p in self.params:
            m = re.match(r"^FX(\d)_", p["key"] or "")
            if m and int(m.group(1)) in label and p["id"] < 1982:
                self.assertTrue(p["name"].startswith(label[int(m.group(1))]) or not p["name"].startswith("FX"), p)

    def test_engine_params_belong_to_their_engine(self):
        for p in self.params:
            if p["section"] in ("engine1", "engine2"):
                self.assertTrue(p["key"].startswith("Engine%s_" % p["section"][-1]), p)
            if p["section"] in ("filter1", "filter2"):
                self.assertTrue(p["key"].startswith("Filter%s_" % p["section"][-1]), p)

    # ---- enums --------------------------------------------------------------------------------------------------
    def test_enum_encoding(self):
        e = {k: {x["name"]: x["value"] for x in v} for k, v in self.cat["enums"].items() if isinstance(v, list)}
        self.assertEqual(e["engineTypes"], {"Analog": 0.0, "Wavetable": 0.25, "Sample": 0.5, "Harmonic": 0.75, "Modal": 1.0})
        self.assertEqual(len(e["filterTypes"]), 16)
        self.assertEqual(e["filterTypes"]["SEM"], 0.0)
        self.assertEqual(e["filterTypes"]["Rage"], 1.0)
        self.assertEqual(len(e["fxTypes"]), 24)
        self.assertEqual(e["fxTypes"]["None"], 0.0)
        self.assertEqual(e["fxTypes"]["Corroder"], 1.0)
        self.assertAlmostEqual(e["fxTypes"]["Reverb"], 1 / 23, places=5)
        self.assertEqual(e["randomTypes"]["Binary"], 0.5)
        for k, v in e.items():
            vals = list(v.values())
            self.assertEqual(vals, sorted(vals), k)
            self.assertEqual(len(set(vals)), len(vals), k)
            n = len(vals)
            for i, x in enumerate(vals):
                self.assertAlmostEqual(x, i / (n - 1), places=5)

    def test_enum_versions_end_at_the_current_lists(self):
        ev = self.cat["enumVersions"]
        for k, levels in ev.items():
            self.assertEqual([x["since"] for x in levels], sorted((x["since"] for x in levels),
                                                                 key=lambda s: tuple(int(i) for i in s.split("."))))
            self.assertEqual(levels[-1]["items"], [x["name"] for x in self.cat["enums"][k]], k)
            # Pigments.xml's 0.5.1 filter list repeats "SEM" (dropped again in 0.8.6); every other step only grows.
            sizes = [len(set(x["items"])) for x in levels]
            self.assertEqual(sizes, sorted(sizes), k)
        self.assertEqual([len(x["items"]) for x in ev["engineTypes"]], [2, 3, 4, 5])

    # ---- modulation ---------------------------------------------------------------------------------------------
    def test_mod_sources(self):
        tokens = [s["token"] for s in self.cat["modSources"]]
        self.assertEqual(len(tokens), len(set(tokens)))
        for t in ("Macro 1", "Macro 4", "Velo", "AT", "MW", "KBD", "EXP", "Env VCA", "Env 2", "Env 3", "LFO 1", "LFO 3",
                  "Func 1", "Func 3", "Comb 1", "Comb 3", "Turing", "S&H", "Binary"):
            self.assertIn(t, tokens)
        colors = {s["color"] for s in self.cat["modSources"]}
        self.assertLessEqual({"key", "env", "lfo", "func", "rand", "comb", "macro"}, colors)

    def test_mod_destinations(self):
        dests = self.cat["modDestinations"]
        tokens = [d["token"] for d in dests]
        self.assertEqual(len(tokens), len(set(tokens)))
        self.assertEqual(len(tokens), 614)  # 595 listed in Pigments.xml + 19 legacy tokens that presets still use
        by_token = {d["token"]: d for d in dests}
        for t, key in (("F1 Cutoff", "Filter1_Cutoff"), ("FX1 Dry/Wet", "FX1_Dry_Wet"), ("WT1 FrameIndex", "Engine1_WTOsc_FrameIndex"),
                       ("Env1 Release", "Env1_Release"), ("FX9 Dry/Wet", "FX9_Dry_Wet"), ("LFO2 Rate", "LFO2_RateUnSynced")):
            self.assertEqual(self.by_id[by_token[t]["paramId"]]["key"], key, t)
        mapped = [d for d in dests if d["paramId"] is not None]
        self.assertGreaterEqual(len(mapped), 420)
        for d in mapped:
            self.assertTrue(self.by_id[d["paramId"]]["writable"], d)

    def test_legacy_destinations_resolve_to_engine_params(self):
        by_token = {d["token"]: d for d in self.cat["modDestinations"]}
        for e in (1, 2):
            for kind in ("WT", "SG"):
                self.assertEqual(self.by_id[by_token["%s%d Fine" % (kind, e)]["paramId"]]["key"], "Engine%d_Fine" % e)
                self.assertEqual(self.by_id[by_token["%s%d Coarse" % (kind, e)]["paramId"]]["key"], "Engine%d_Coarse" % e)
            self.assertEqual(self.by_id[by_token["VA%d Fine Tune" % e]["paramId"]]["key"], "Engine%d_Fine" % e)
            self.assertEqual(self.by_id[by_token["VA%d Coarse Tune" % e]["paramId"]]["key"], "Engine%d_Coarse" % e)
            self.assertEqual(self.by_id[by_token["SG%d Size" % e]["paramId"]]["key"],
                             "Engine%d_SampleGranularOsc_GrainSizeAbsolute" % e)

    def test_fx_mod_destinations_map_per_effect_type(self):
        by_token = {d["token"]: d for d in self.cat["modDestinations"]}
        fx_types = {e["name"] for e in self.cat["enums"]["fxTypes"]}
        for k in range(1, 10):
            for n in range(1, 10):
                d = by_token["FX%d Mod%d" % (k, n)]
                self.assertIsNone(d["paramId"])
                for t, pid in d.get("paramIdByType", {}).items():
                    self.assertIn(t, fx_types)
                    p = self.by_id[pid]
                    self.assertTrue(p["writable"])
                    self.assertTrue(p["key"].startswith("FX%d_" % k), (d, p))
                    self.assertEqual(p["requires"]["types"] and t in p["requires"]["types"], True, (d, p))
        # Reverb: Mod3 is Decay, Mod4 Size, Mod5 Pre Delay (the highlight bindings of the Reverb panel)
        rev = {n: self.by_id[by_token["FX1 Mod%d" % n]["paramIdByType"]["Reverb"]]["key"] for n in (3, 4, 5)}
        self.assertEqual(rev, {3: "FX1_Dattorro_Decay", 4: "FX1_Dattorro_E_Size", 5: "FX1_Dattorro_Predelay"})

    def test_every_destination_in_factory_presets_is_listed(self):
        """Destination tokens of the Modulations_<Dest>_<Src>_* keys of all 1,819 factory presets (recorded in
        Tests/data/pigments-observed-destinations.json by build-pigments-catalog.py --verify-nks)."""
        with open(OBSERVED, encoding="utf8") as f:
            observed = json.load(f)["destinations"]
        self.assertGreaterEqual(len(observed), 470)
        listed = {d["token"] for d in self.cat["modDestinations"]}
        self.assertEqual([t for t in observed if t not in listed], [])

    def test_destinations_of_installed_factory_presets_are_listed(self):
        """Same check against a sample of the installed presets, when Pigments is installed."""
        if not os.path.isdir(PRESETS):
            self.skipTest("Pigments factory presets not installed")
        files = sorted(f for f in os.listdir(PRESETS) if f.endswith(".nksf"))[::20]
        self.assertTrue(files)
        sources = sorted((s["token"] for s in self.cat["modSources"]), key=len, reverse=True)
        listed = {d["token"] for d in self.cat["modDestinations"]}
        pat = re.compile(rb"Modulations_([\x20-\x7e]+?)_(?:Amount|SideChainAmount|SideChain|Activated)(?=[\x00-\x20]|$)")
        seen = set()
        for name in files:
            with open(os.path.join(PRESETS, name), "rb") as f:
                data = f.read()
            for m in pat.finditer(data):
                rest = m.group(1).decode("ascii")
                for s in sources:
                    if rest.endswith("_" + s):
                        seen.add(rest[:-len(s) - 1])
                        break
        self.assertTrue(seen)
        self.assertEqual(sorted(seen - listed), [])

    def test_catalog_is_ordered_for_the_swift_reader(self):
        # PigmentsCatalog.swift numbers a section's sub-pages by first appearance in `params`.
        sec_rank = {s: i for i, s in enumerate(SECTION_IDS)}
        last = (-1, -1)
        first_seen = {}
        for p in self.params:
            if not p["section"]:
                continue
            self.assertGreaterEqual(sec_rank[p["section"]], last[0], p)
            last = (sec_rank[p["section"]], 0)
            first_seen.setdefault((p["section"], p["subpage"]), len(first_seen))
        # "Tune" is the first sub-page of both engines and "Main" the first of every filter/FX/Random section
        first = {}
        for p in self.params:
            if p["section"] and p["section"] not in first:
                first[p["section"]] = p["subpage"]
        for s in ("engine1", "engine2"):
            self.assertEqual(first[s], "Tune")
        self.assertEqual(first["filter1"], "Main")
        self.assertEqual(first["fxA1"], "Main")


if __name__ == "__main__":
    unittest.main()
