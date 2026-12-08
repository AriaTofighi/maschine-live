#!/usr/bin/env python3
"""Generate mac/PigmentsKit/Resources/catalog.json from Arturia Pigments' own resource files.

Run with `python3 -I scripts/build-pigments-catalog.py` (stdlib only, no network).

Inputs (all read-only):
  <resources>/Reference_ParamNames.xml  `<vst>` section: archive key + VST3 display name, indexed by VST3 ParamID
                                         (valid for ParamIDs 0..1981; Pigments 7 appended more parameters after it was written)
  <resources>/Pigments.xml              block/param definitions (`<vst>` section expands to the ParamID order for 0..2271),
                                         and every `item_list` (engine/filter/FX/random types, mod sources/destinations)
  --au-dump FILE                         JSON from scripts/dump-pigments-params.swift (address = VST3 ParamID, AU name, flags)
  --pigments-bundle DIR                  only for the version string (Info.plist)

Optional verification against the factory presets:
  --verify-nks DIR                       scans the *.nksf archives and prints a JSON report (key coverage, enum decoding,
                                         wavetable agreement, mod route grammar) to stdout instead of writing the catalog.

Output: the catalog (schema in docs/PIGMENTS-SOUND-DESIGN-PLAN.md and docs/PIGMENTS-CATALOG-NOTES.md).
"""
import argparse
import collections
import json
import os
import plistlib
import re
import subprocess
import tempfile
import sys
import xml.etree.ElementTree as ET

DEFAULT_RESOURCES = "/Library/Arturia/Pigments/resources"
DEFAULT_BUNDLE = "/Library/Arturia/Pigments/Pigments.vst3"
REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEFAULT_OUT = os.path.join(REPO, "mac/PigmentsKit/Resources/catalog.json")

# ParamIDs below this index are described by Reference_ParamNames.xml `<vst>` (index == ParamID).
REFERENCE_LIMIT = 1982
# Pigments.xml `<vst>` expands to exactly the AU parameters 0..EXPANSION_LIMIT-1; ParamIDs above are Arturia
# hardware-controller parameters (read-only).
FX_SLOT_NAMES = ["A1", "A2", "A3", "B1", "B2", "B3", "AUX1", "AUX2", "AUX3"]
FX_SECTIONS = ["fxA1", "fxA2", "fxA3", "fxB1", "fxB2", "fxB3", "fxAux1", "fxAux2", "fxAux3"]
FX_TITLES = ["FX A1", "FX A2", "FX A3", "FX B1", "FX B2", "FX B3", "FX Aux 1", "FX Aux 2", "FX Aux 3"]

SECTIONS = (
    [("engine1", "Engine 1", "Synth"), ("engine2", "Engine 2", "Synth"), ("utility", "Utility", "Synth"),
     ("filter1", "Filter 1", "Synth"), ("filter2", "Filter 2", "Synth"), ("routing", "Routing & Amp", "Synth"),
     ("envAmp", "Env Amp", "Modulators"), ("env2", "Env 2", "Modulators"), ("env3", "Env 3", "Modulators")]
    + [("lfo%d" % i, "LFO %d" % i, "Modulators") for i in (1, 2, 3)]
    + [("func%d" % i, "Function %d" % i, "Modulators") for i in (1, 2, 3)]
    + [("rand%d" % i, "Random %d" % i, "Modulators") for i in (1, 2, 3)]
    + [("comb%d" % i, "Combinate %d" % i, "Modulators") for i in (1, 2, 3)]
    + [(s, t, "FX") for s, t in zip(FX_SECTIONS, FX_TITLES)]
    + [("arp", "Arp/Seq", "Global"), ("global", "Macros & Global", "Global")]
)

# ---------------------------------------------------------------------------------------------------------------------
# Loading
# ---------------------------------------------------------------------------------------------------------------------


def load_reference(resources):
    text = open(os.path.join(resources, "Reference_ParamNames.xml"), encoding="utf8").read()
    vst = text[text.index("<vst>"):text.index("</vst>")]
    internal = text[text.index("<internal>"):]
    params = re.findall(r'<param name="([^"]*)" display_name="([^"]*)"', vst)
    mods = re.findall(r'<param name="(Modulations_[^"]*)"', internal)
    return params, mods


class PigmentsXML:
    def __init__(self, resources):
        self.root = ET.parse(os.path.join(resources, "Pigments.xml")).getroot()
        self.lists = {il.get("name"): il for il in self.root.iter("item_list") if il.get("name") and len(il)}

    def flat(self, name):
        out = []
        for c in self.lists[name]:
            if c.tag == "item":
                out.append(c.get("text"))
            elif c.tag == "item_list":
                out += self.flat(c.get("name"))
        return out

    def versioned_lists(self, block, param="ModuleType"):
        """[(list name, since version)] of the first `<block name=block><param name=param>` carrying versioned lists."""
        for b in self.root.iter("block"):
            if b.get("name") == block:
                for p in b:
                    if p.tag == "param" and p.get("name") == param:
                        refs = [(c.get("name"), c.get("version")) for c in p
                                if c.tag == "item_list" and c.get("version")]
                        if refs:
                            return refs
        raise KeyError(block)

    def random_lists(self):
        for p in self.root.iter("param"):
            if p.get("name") == "Random1_ModuleType":
                return [(c.get("name"), c.get("version")) for c in p if c.tag == "item_list"]
        raise KeyError("Random1_ModuleType")

    def expand_vst(self):
        """Expand the `<vst>` section in document order -> [(key, display name)] (index == ParamID)."""
        out = []

        def nb(b):
            v = b.get("nbblock")
            try:
                return int(v) if v is not None else None
            except ValueError:
                return None

        def walk(node, keyp, disp, ctx):
            for c in node:
                if c.tag == "block":
                    n, name, dn = nb(c), c.get("name", ""), c.get("display_name")
                    for i in range(1, (n or 1) + 1):
                        idx = i if (n and n > 1) else None
                        kp = keyp + ([name + (str(idx) if idx else "")] if name else [])
                        nctx = dict(ctx)
                        if name == "Engine":
                            nctx["engine"] = i
                        if name == "FX":
                            nctx["fx"] = i
                        d = (name if dn is None else dn) + (str(idx) if idx else "")
                        d = d.replace("IDX_Engine", str(nctx.get("engine", ""))).replace("IDX_FX", str(nctx.get("fx", "")))
                        if name == "FX":
                            d = "FX " + FX_SLOT_NAMES[i - 1]
                        elif name == "Engine":
                            d = ""
                        walk(c, kp, disp + ([d] if d else []), nctx)
                elif c.tag == "param":
                    pn = c.get("name")
                    dn = c.get("display_name", pn).replace("IDX_Engine", str(ctx.get("engine", "")))
                    out.append(("_".join(keyp + [pn]), " ".join(p for p in disp + [dn] if p)))

        walk(self.root.find("vst"), [], [], {})
        return out


def enum_levels(xml, refs):
    """[(since, [items])] sorted by version."""
    return [(since, xml.flat(name)) for name, since in refs]


def encode(items, name):
    n = len(items)
    return round(items.index(name) / (n - 1), 6)


# ---------------------------------------------------------------------------------------------------------------------
# Parameter table
# ---------------------------------------------------------------------------------------------------------------------

NON_WRITABLE_KEYS = {
    "VST3_PitchBend", "VST3_CtrlSustainOnOff", "VST3_CtrlAllNotesOff", "VST3_AfterTouch", "VST3_CtrlExpression",
    "VST3_CtrlAllSoundsOff", "VST3_CtrlModWheel",
}


def build_params(ref, au, expansion):
    params = []
    keys_seen = set()
    for addr in sorted(au):
        a = au[addr]
        key, name = None, a["name"]
        if addr < REFERENCE_LIMIT:
            key, name = ref[addr][0], ref[addr][1]
        elif addr < len(expansion):
            key = expansion[addr][0]
            assert expansion[addr][1] == a["name"], (addr, expansion[addr], a["name"])
        flags = a["flags"]
        writable = bool(flags & 0x80000000) and key is not None
        low = name.lower()
        if (key in NON_WRITABLE_KEYS or "(removed)" in low or "outgainreduction" in low
                or low.endswith(" unused") or (key or "").split("_")[-1].startswith("Unused")):
            writable = False
        if key is not None:
            assert key not in keys_seen, key
            keys_seen.add(key)
        params.append({"id": addr, "name": name, "key": key, "writable": writable,
                       "section": None, "subpage": None, "order": None, "priority": None, "requires": None})
    return params


# ---------------------------------------------------------------------------------------------------------------------
# Layout
# ---------------------------------------------------------------------------------------------------------------------


class Layout:
    def __init__(self, params):
        self.params = params
        self.by_key = {p["key"]: p for p in params if p["key"]}
        self.assigned = {}
        self.rank = {}  # (section, subpage) -> creation rank; PigmentsCatalog.swift orders sub-pages by first appearance

    def put(self, section, subpage, order, key, priority, requires=None):
        assert len(subpage) <= 10, subpage
        p = self.by_key.get(key)
        if p is None:
            raise KeyError("no parameter with key %r" % key)
        if not p["writable"]:
            raise ValueError("%s is not writable" % key)
        if p["id"] in self.assigned:
            raise ValueError("%s assigned twice" % key)
        self.assigned[p["id"]] = True
        self.rank.setdefault((section, subpage), len([k for k in self.rank if k[0] == section]))
        p.update(section=section, subpage=subpage, order=order, priority=priority, requires=requires)

    def page(self, section, subpage, items, prio, requires=None, page_index=0, step=2):
        """items: list of key | (key, order). Sequential order for bare keys (skipping explicit orders)."""
        used = {o for k, o in (i for i in items if isinstance(i, tuple))}
        nxt = 0
        for it in items:
            if isinstance(it, tuple):
                key, order = it
            else:
                while nxt in used:
                    nxt += 1
                key, order = it, nxt
                used.add(nxt)
            assert 0 <= order <= 7, (section, subpage, key, order)
            self.put(section, subpage, order, key, prio + min(page_index * step + (1 if order >= 4 else 0), 9), requires)


def L(*a, **k):
    return a


def build_layout(params, xml_enums):
    lay = Layout(params)
    page = lay.page

    # ---- Engines ------------------------------------------------------------------------------------------------
    for e in (1, 2):
        sec = "engine%d" % e
        slot = sec
        E = "Engine%d_" % e

        def req(t):
            return {"slot": slot, "types": [t]}

        common = [(E + "Coarse", 0), (E + "Fine", 1), (E + "Bypass", 7)]

        # Wavetable
        W = E + "WTOsc_"
        r = req("Wavetable")
        page(sec, "Tune", [(W + "FrameIndex", 2), (W + "MainVolume", 3), (W + "Phase", 4)], 10, r, 0)
        page(sec, "Unison", [W + "UnisonOn", W + "UnisonMode", W + "UnisonVoices", W + "UnisonDetune", W + "UnisonStereo",
                             W + "UnisonChord", W + "UnisonMix", W + "Unison_PhaseControl"], 10, r, 1)
        page(sec, "Freq/Ring", [W + "FMType", W + "FMAmount"], 10, r, 2)
        page(sec, "Phase Mod", [W + "PMAmount", W + "Sync"], 10, r, 3)
        page(sec, "Phase Tfm", [W + "PhaseDist", W + "PDAmount"], 10, r, 4)
        page(sec, "Wavefold", [W + "Fold", W + "FoldAmount"], 10, r, 5)
        page(sec, "Modulator", [W + "ModOscVolume", W + "ModOscCoarse", W + "ModOscFreq", W + "ModOscFine", W + "ModOscRatio"],
             10, r, 6)

        # Analog
        A = E + "VA3Osc_"
        r = req("Analog")
        page(sec, "Tune", [(A + "PitchDriftST", 2)], 10, r, 0)
        page(sec, "Osc 1", [A + "Osc1Range", A + "Osc1PulseWidth", A + "Osc1Volume", A + "Osc1FM"], 10, r, 1)
        page(sec, "Osc 2", [A + "Osc2Range", A + "Osc2Detune", A + "Osc2PulseWidth", A + "Osc2Volume", A + "Osc2FM",
                            A + "Osc2FreqOffset"], 10, r, 2)
        page(sec, "Osc 3", [A + "Osc3Range", A + "Osc3Detune", A + "Osc3PulseWidth", A + "Osc3Volume", A + "Osc3FreqOffset"],
             10, r, 3)
        page(sec, "Noise/Mod", [A + "NoiseType", A + "NoiseGain", A + "ModMix", A + "FMGain"], 10, r, 4)
        page(sec, "Unison", [A + "UnisonOn", A + "Unison_Mode", A + "UnisonVoices", A + "Unison_Detune", A + "Unison_Stereo",
                             A + "Unison_Chord", A + "Unison_Mix"], 10, r, 5)

        # Sample
        S = E + "SampleGranularOsc_"
        r = req("Sample")
        page(sec, "Tune", [(S + "MainVolume", 2), (S + "Start", 3), (S + "Speed", 4), (S + "SamplePick", 5),
                           (S + "SinglePick", 6)], 10, r, 0)
        page(sec, "Grain", [S + "GrainSizeRatioContinuous", S + "GrainSizeAbsolute", S + "GrainSizeSynced",
                            S + "GrainSizeRatio", S + "GranularPhaseHelper_RateUnSynced", S + "GranularPhaseHelper_RateSynced",
                            S + "GranularPhaseHelper_AllRateSynced", S + "Envelope"], 10, r, 1)
        page(sec, "Random", [S + "RandomStart", S + "RandomDirection", S + "RandomPitch", S + "RandomSize",
                             S + "RandomDensity", S + "RandomVolume", S + "RandomPan", S + "EnvelopeParam"], 10, r, 2)
        page(sec, "Unison", [S + "UnisonVoices", S + "UnisonDetune", S + "UnisonStereo", S + "UnisonChord", S + "UnisonMix",
                             S + "Unison_PhaseControl", S + "Width"], 10, r, 3)
        page(sec, "Mod", [S + "RingModAmount", S + "FMAmount", S + "ModOscVolume", S + "ModOscCoarse", S + "ModOscFreq",
                          S + "ModOscFine", S + "ModOscRatio"], 10, r, 4)
        page(sec, "Reson", [S + "Filter", S + "ResonatorDryWet", S + "ResonatorFcCoarse", S + "ResonatorQ",
                            S + "ResonatorInharmonicity", S + "BitCrushDecimate", S + "BitCrushBitDepth", S + "BitCrushMode"],
             10, r, 5)
        page(sec, "Slots", [S + "Slot%d_Gain" % i for i in range(1, 7)], 10, r, 6)

        # Harmonic
        H = E + "HarmonicOsc_"
        r = req("Harmonic")
        page(sec, "Tune", [(H + "Volume", 2), (H + "HarmNb", 3), (H + "AmpSmoother", 4), (H + "Ratio", 5), (H + "FM", 6)],
             10, r, 0)
        page(sec, "Spectrum", [H + "Tilt", H + "TiltOffset", H + "OddEven", H + "FormSection", H + "FormDepth",
                               H + "FormAB", H + "FormA", H + "FormB"], 10, r, 1)
        page(sec, "Window", [H + "SelEffect", H + "PartialSelect", H + "PartialWindow", H + "ParSeFM", H + "ParSeGain",
                             H + "Limit", H + "HiPassOn", H + "LoPassOn"], 10, r, 2)
        page(sec, "Clust/Shep", [H + "ClusterSize", H + "ClusterDW", H + "ClusterSelect", H + "ClusterWindow",
                                 H + "ShepPhi", H + "ShepGain", H + "ShepSelect", H + "ShepWindow"], 10, r, 3)
        page(sec, "Imaging", [H + "SelStereo", H + "StereoOdd", H + "StereoEven", H + "StereoRndDepth", H + "StereoRndRate",
                              H + "StereoPerDepth", H + "StereoPeriods"], 10, r, 4)
        page(sec, "Modulator", [H + "ModOscVolume", H + "ModOscCoarse", H + "ModOscFreq", H + "ModOscFine", H + "ModOscRatio"],
             10, r, 5)

        # Modal
        M = E + "ModalEngine_"
        r = req("Modal")
        page(sec, "Tune", [(M + "ResoOutGain", 2), (M + "PartialsNb", 3), (M + "Decay", 4), (M + "Brilliance", 5),
                           (M + "BassF0Level", 6)], 10, r, 0)
        page(sec, "Warp", [M + "HarmShaperAmt", M + "Spread", M + "DuoSawDetune", M + "WarpAmount", M + "WarpShape",
                           M + "WarpRange", M + "WarpQuantize"], 10, r, 1)
        FR = M + "NoiseExciter_"
        page(sec, "Friction", [FR + "Volume", FR + "LP", FR + "HP", FR + "SampleHold_Density",
                               FR + "SampleGranularOsc_GranularPhaseHelper_RateUnSynced",
                               FR + "SampleGranularOsc_GranularPhaseHelper_AllRateSynced",
                               FR + "SampleGranularOsc_Coarse",
                               FR + "SampleGranularOsc_GranularPhaseHelper_RateSynced"], 10, r, 2)
        CO = M + "CollisionExciter_"
        page(sec, "Collision", [CO + "Volume", CO + "LP", CO + "HP", CO + "Mallet_Stiffness", CO + "Mallet_Tone",
                                CO + "Mallet_Attack", CO + "Simpler_KeyTrack", CO + "Simpler_Coarse"], 10, r, 3)

        # engine-independent tune page items (requires null)
        page(sec, "Tune", common, 10, None, 0)

    # ---- Utility ------------------------------------------------------------------------------------------------
    page("utility", "Osc", ["Utility_GlobalOnOff", "Utility_OscillatorType", "Utility_Osc_OnOff", "Utility_Osc_Coarse",
                            "Utility_Osc_Fine", "Utility_Osc_PW"], 20, None, 0)
    for n in (1, 2):
        N = "Utility_Noise%d_" % n
        page("utility", "Noise %d" % n, [N + "OnOff", N + "Coarse", N + "KeyTrack", N + "PhaseRetrigMode", N + "Slot1_TrimStop",
                                         N + "Slot1_LoopOn", N + "Filter"], 20, None, n)

    # ---- Filters ------------------------------------------------------------------------------------------------
    filter_types = {
        "SEM": ["SEM_MultiModeGUI"],
        "Matrix 12": [],
        "Mini": ["MiniFilter_InGain"],
        "MultiMode": ["MultiModeBiquad_Waveshaper_Drive"],
        "Surgeon": ["SurgeonFilter_Spread"],
        "Comb": ["CombFilter_FilterType", "CombFilter_Freq", "CombFilter_Gain", "CombFilter_KbdAmount",
                 "CombFilter_DampingFreq", "CombFilter_AllPassFreq"],
        "Phaser": ["PhaserFilter_Feedback"],
        "Formant": ["FormantFilter_FreqShift", "FormantFilter_Vowel", "FormantFilter_Q", "FormantFilter_Blend"],
        "LowPassGate": ["LowPassGate_LevelOffset", "LowPassGate_Mode", "LowPassGate_VactrolTime"],
        "Jup-8": [],
        "MS-20": [],
        "Cluster": ["MultiPeakFilter_Spread"],
        "Lofi": ["LofiFilter_DownSampleFreq", "LofiFilter_Jitter", "LofiFilter_PreFilterOn", "LofiFilter_PreFilterFreqShift",
                 "LofiFilter_PostFilterOn", "LofiFilter_PostFilterFreqShift"],
        "Ripple": ["Ripple_Amount", "Ripple_DryPath", "Ripple_DriveInternal", "Ripple_FeedbackInternal", "Ripple_Mode"],
        "Reverb": ["ReverbFilter_Damping", "ReverbFilter_Waveshaper_Drive"],
        "Rage": ["Rage_Distortion_Disto_Drive", "Rage_PresetDisto"],
    }
    assert set(filter_types) == set(xml_enums["filterTypes"]), set(xml_enums["filterTypes"]) ^ set(filter_types)
    for f in (1, 2):
        sec = "filter%d" % f
        F = "Filter%d_" % f
        page(sec, "Main", [F + "Cutoff", F + "Resonance", F + "Bypass", F + "Volume", F + "Pan", F + "FMAmount"], 12, None, 0)
        for t, ks in filter_types.items():
            if ks:
                page(sec, "Mode", [F + k for k in ks], 12, {"slot": sec, "types": [t]}, 1)

    # ---- Routing & Amp ------------------------------------------------------------------------------------------
    page("routing", "Amp", ["Filter_Routing", "VCA_Amount", "VCA_Pan", "Voice_Send_Level", "Aux_Routing"], 12, None, 0)
    page("routing", "Engines", ["FilterMix_Engine1Volume", "FilterMix_Engine1FilterMix", "FilterMix_Engine2Volume",
                                "FilterMix_Engine2FilterMix"], 12, None, 1)
    page("routing", "Sub/Noise", ["FilterMix_UtilitySOVolume", "FilterMix_UtilityN1Volume", "FilterMix_UtilityN2Volume",
                                  "FilterMix_UtilitySOFilterMix", "FilterMix_UtilityN1FilterMix", "FilterMix_UtilityN2FilterMix",
                                  "FilterMix_UtilitySORouting"], 12, None, 2)

    # ---- Envelopes ----------------------------------------------------------------------------------------------
    for sec, n, base in (("envAmp", 1, 30), ("env2", 2, 34), ("env3", 3, 37)):
        V = "Env%d_" % n
        page(sec, "ADSR", [V + "Attack", V + "Decay", V + "Sustain", V + "Release"], base, None, 0)
        page(sec, "Shape", [V + "AttackCurve", V + "DecayCurve", V + "ReleaseLink", V + "ADRMode"], base, None, 1)

    # ---- LFO / Function ----------------------------------------------------------------------------------------
    for i in (1, 2, 3):
        V = "LFO%d_" % i
        page("lfo%d" % i, "Main", [V + "RateUnSynced", V + "AllRateSynced", V + "Waveform", V + "Symmetry", V + "Unipolar",
                                   V + "PhaseInit", V + "Smooth", V + "Fade"], 40 + i, None, 0, step=1)
        page("lfo%d" % i, "More", [V + "KbTrackingAmount", V + "RateSynced"], 44 + i, None, 1, step=1)
        V = "Function%d_" % i
        page("func%d" % i, "Main", [V + "RateUnSynced", V + "AllRateSynced", V + "Bipolar", V + "Scale", V + "RateSynced"],
             48 + i, None, 0, step=1)

    # ---- Random -------------------------------------------------------------------------------------------------
    random_types = xml_enums["randomTypes"]
    rand_keys = {  # slot -> (turing, s&h, binary, rate keys)
        1: (["RandTuring_Flip", "RandTuring_Bits"], ["RandSnH1_RiseTime", "RandSnH1_FallTime", "RandSnH1_LinkTimes"],
            ["RandBinary1_Probability", "RandBinary1_Correlation"],
            ["RandTuring_RateUnSynced", "RandTuring_AllRateSynced", "RandTuring_RateSynced"]),
        2: (["RandTuring2_Flip", "RandTuring2_Bits"], ["RandSnH_RiseTime", "RandSnH_FallTime", "RandSnH_LinkTimes"],
            ["RandBinary2_Probability", "RandBinary2_Correlation"],
            ["RandSnH_RateUnSynced", "RandSnH_AllRateSynced", "RandSnH_RateSynced"]),
        3: (["RandTuring3_Flip", "RandTuring3_Bits"], ["RandSnH3_RiseTime", "RandSnH3_FallTime", "RandSnH3_LinkTimes"],
            ["RandBinary_Probability", "RandBinary_Correlation"],
            ["RandBinary_RateUnSynced", "RandBinary_AllRateSynced", "RandBinary_RateSynced"]),
    }
    for i in (1, 2, 3):
        sec = "rand%d" % i
        tur, snh, binr, rates = rand_keys[i]
        rnh = ["Random%d_RnH_%s" % (i, s) for s in ("Smooth", "Unipolar", "Jitter", "Distance")]
        for t, ks in (("Turing", tur), ("Sample & Hold", snh), ("Binary", binr), ("Random", rnh)):
            assert t in random_types, t
            page(sec, "Main", ks, 48, {"slot": sec, "types": [t]}, 0, step=1)
        page(sec, "Main", [(rates[0], 4), (rates[1], 5), (rates[2], 6)], 48, None, 0, step=1)

    # ---- Combinate ----------------------------------------------------------------------------------------------
    for i in (1, 2, 3):
        C = "Combinate%d_" % i
        page("comb%d" % i, "Main", [C + "Amount", C + "EnvFollower_Attack", C + "EnvFollower_Release",
                                    C + "EnvFollower_Threshold"], 52, None, 0, step=1)

    # ---- FX -----------------------------------------------------------------------------------------------------
    fx_blocks = {
        "None": [], "Reverb": ["Dattorro"], "ParamEq": ["ParamEq"], "Distortion Deprecated": ["Waveshaper"],
        "Wavefolder Deprecated": ["Wavefolder"], "Overdrive Deprecated": ["TS808"], "Chorus": ["Chorus"],
        "Phaser": ["Phaser"], "Delay": ["Delay"], "Multi Filter": ["MultiModeFilter"], "StereoPan": ["StereoPan"],
        "Flanger": ["Flanger"], "Bitcrusher": ["BitCrusher"], "Compressor": ["Compressor"], "Tape Echo": ["TapeEcho"],
        "PS Delay": ["OctaverDelay"], "Multiband": ["MultibandCompressor"], "Chorus JUN-6": ["Juno6Chorus"],
        "BL-20 Flanger": ["FlangerBelLite"], "Distortion": ["Disto", "DistoFilter", "Distortion"],
        "Shimmer": ["Shimmer"], "Super Unison": ["SuperUnison"], "Vocoder": ["PigmentsVocoder"], "Corroder": ["Corroder"],
    }
    assert set(fx_blocks) == set(xml_enums["fxTypes"]), set(xml_enums["fxTypes"]) ^ set(fx_blocks)
    fx_order = {  # importance order of type specific keys (suffix after FX<n>_); anything missing is appended by id
        "Reverb": ["Dattorro_Decay", "Dattorro_E_Size", "Dattorro_Predelay", "Dattorro_Damping", "Dattorro_LPBandWith",
                   "Dattorro_HPBandWith", "Dattorro_MSMix"],
        "Distortion Deprecated": ["Waveshaper_Drive", "Waveshaper_OutGain"],
        "Wavefolder Deprecated": ["Wavefolder_Drive", "Wavefolder_OutputGain"],
        "Overdrive Deprecated": ["TS808_Drive", "TS808_Tone", "TS808_Level"],
        "Chorus": ["Chorus_Freq", "Chorus_Depth", "Chorus_Delay", "Chorus_Feedback", "Chorus_StereoMode", "Chorus_LFOShape"],
        "Phaser": ["Phaser_Freq", "Phaser_Feedback", "Phaser_LFOAmount", "Phaser_LFOSimple_RateUnSynced",
                   "Phaser_LFOSimple_RateSynced", "Phaser_NPoles", "Phaser_Stereo"],
        "Delay": ["Delay_DelayTimeMs", "Delay_DelayTimeSynced", "Delay_DelayFineMs", "Delay_Feedback", "Delay_HPFreq",
                  "Delay_LPFreq", "Delay_StereoWidth", "Delay_StereoWidthPP", "Delay_StereoMode"],
        "Multi Filter": ["MultiModeFilter_Freq", "MultiModeFilter_Q", "MultiModeFilter_CombFreq"],
        "StereoPan": ["StereoPan_Amount", "StereoPan_Pan", "StereoPan_LFOSimple_RateUnSynced", "StereoPan_LFOSimple_RateSynced"],
        "Flanger": ["Flanger_Chorus_Freq", "Flanger_DepthFlanger", "Flanger_FeedBackMag", "Flanger_MinDelay",
                    "Flanger_Chorus_RateSynced", "Flanger_FBPolarity", "Flanger_Chorus_StereoMode", "Flanger_Chorus_LPFfc",
                    "Flanger_Chorus_HPFfc", "Flanger_Chorus_LFOShape"],
        "Bitcrusher": ["BitCrusher_Bitdepth", "BitCrusher_Downsample", "BitCrusher_Frequency", "BitCrusher_Jitter",
                       "BitCrusher_Scale", "BitCrusher_HP_Freq", "BitCrusher_LP_Freq"],
        "Compressor": ["Compressor_Threshold", "Compressor_Ratio", "Compressor_Attack", "Compressor_Release",
                       "Compressor_Makeup", "Compressor_OutputGain"],
        "Tape Echo": ["TapeEcho_DelayTime", "TapeEcho_DelayTimeSynced", "TapeEcho_DelayTimeFine", "TapeEcho_Intensity",
                      "TapeEcho_InputVolume", "TapeEcho_StereoWidth", "TapeEcho_StereoWidthPP", "TapeEcho_DelayType"],
        "PS Delay": ["OctaverDelay_DelayTimeMs", "OctaverDelay_DelayTimeSynced", "OctaverDelay_Feedback",
                     "OctaverDelay_PitchShift", "OctaverDelay_Spray", "OctaverDelay_HPFreq", "OctaverDelay_LPFreq",
                     "OctaverDelay_DelayOffset", "OctaverDelay_Detune"],
        "Chorus JUN-6": ["Juno6Chorus_RateHz", "Juno6Chorus_RateSync", "Juno6Chorus_DepthMs", "Juno6Chorus_ManLFOPhase"],
        "BL-20 Flanger": ["FlangerBelLite_Regen", "FlangerBelLite_AutoRateUnSync", "FlangerBelLite_AutoRateSync",
                          "FlangerBelLite_AutoDepth", "FlangerBelLite_ReverseMod", "FlangerBelLite_Stereo Input Mix",
                          "FlangerBelLite_ManualRange"],
        "Distortion": ["Disto_DriveMain", "Disto_AutoGain", "Distortion_OutputGain", "DistoFilter_Cutoff",
                       "DistoFilter_Resonance", "DistoFilter_Mode", "DistoFilter_Routing", "DistoFilter_OnOff",
                       "DistoFilter_DarkOn"],
        "Shimmer": ["Shimmer_Feedback", "Shimmer_Size", "Shimmer_PitchShift", "Shimmer_Mod", "Shimmer_Ducking",
                    "Shimmer_LPFreq", "Shimmer_Reverb_HPBandWith", "Shimmer_StereoEnhancer_MidSideMix"],
        "Super Unison": ["SuperUnison_Voices", "SuperUnison_Detune", "SuperUnison_Rate", "SuperUnison_Stereo Width",
                         "SuperUnison_HP Freq", "SuperUnison_LP Freq"],
        "Vocoder": ["PigmentsVocoder_Mode", "PigmentsVocoder_Bands", "PigmentsVocoder_Bandwidth", "PigmentsVocoder_Formant",
                    "PigmentsVocoder_Decay", "PigmentsVocoder_Slope", "PigmentsVocoder_Gate", "PigmentsVocoder_Sibilance",
                    "PigmentsVocoder_Enhance", "PigmentsVocoder_LowerBound", "PigmentsVocoder_UpperBound"],
        "Corroder": ["Corroder_Frequency", "Corroder_Band Width", "Corroder_Amount", "Corroder_Modulator Gain",
                     "Corroder_Modulator Noise Mix", "Corroder_Waveshaper_Drive", "Corroder_Stereo Spread"],
    }
    # Types with a custom page structure: [(title, [suffix ...])] after the common Main page head.
    fx_pages = {
        "ParamEq": [
            ("Main", ["ParamEq_Scale"]),
            ("Low Shelf", ["ParamEq_LFShelvCutoff", "ParamEq_LFShelvGain", "ParamEq_LFShelvQ"]),
            ("Peak 1", ["ParamEq_PeakCutoff1", "ParamEq_PeakGain1", "ParamEq_PeakBandwidth1"]),
            ("Peak 2", ["ParamEq_PeakCutoff2", "ParamEq_PeakGain2", "ParamEq_PeakBandwidth2"]),
            ("Peak 3", ["ParamEq_PeakCutoffLast", "ParamEq_PeakGainLast", "ParamEq_PeakBandwidthLast"]),
            ("High Shelf", ["ParamEq_HFShelvCutoff", "ParamEq_HFShelvGain", "ParamEq_HFShelvQ"]),
        ],
        "Multiband": [
            ("Main", ["MultibandCompressor_Input", "MultibandCompressor_Output", "MultibandCompressor_Attack",
                      "MultibandCompressor_Release", "MultibandCompressor_MultibandSplitter_LowMidCrossover",
                      "MultibandCompressor_MultibandSplitter_MidHighCrossover"]),
            ("Low", ["MultibandCompressor_LowOnOff"] + ["MultibandCompressor_CompressorLow_" + s for s in
                     ("OutputGain", "ThresholdBelow", "ThresholdAbove", "RatioBelow", "RatioAbove")]),
            ("Mid", ["MultibandCompressor_CompressorMid_" + s for s in
                     ("OutputGain", "ThresholdBelow", "ThresholdAbove", "RatioBelow", "RatioAbove")]),
            ("High", ["MultibandCompressor_HighOnOff"] + ["MultibandCompressor_CompressorHigh_" + s for s in
                     ("OutputGain", "ThresholdBelow", "ThresholdAbove", "RatioBelow", "RatioAbove")]),
        ],
    }
    for x in range(1, 10):
        sec = FX_SECTIONS[x - 1]
        P = "FX%d_" % x
        prefix_keys = collections.defaultdict(list)  # block -> keys (writable, by id)
        for p in params:
            if p["key"] and p["key"].startswith(P) and p["writable"]:
                suffix = p["key"][len(P):]
                prefix_keys[suffix.split("_")[0]].append(suffix)
        page(sec, "Main", [P + "Dry_Wet", P + "Bypass"], 60, None, 0)
        for t, blocks in fx_blocks.items():
            if not blocks:
                continue
            r = {"slot": sec, "types": [t]}
            members = [s for b in blocks for s in prefix_keys[b]]
            if t in fx_pages:
                pages = fx_pages[t]
                listed = {s for _, ks in pages for s in ks}
                assert listed == set(members), (t, listed ^ set(members))
                for pi, (title, ks) in enumerate(pages):
                    page(sec, title, [(P + k, 2 + n) if title == "Main" else P + k for n, k in enumerate(ks)], 60, r, pi)
                continue
            ordered = list(fx_order.get(t, []))
            assert all(s in members for s in ordered), (t, [s for s in ordered if s not in members])
            ordered += [s for s in members if s not in ordered]
            assert set(ordered) == set(members), t
            chunks = [ordered[:6]] + [ordered[i:i + 8] for i in range(6, len(ordered), 8)]
            for pi, ch in enumerate(chunks):
                if pi == 0:
                    page(sec, "Main", [(P + k, 2 + n) for n, k in enumerate(ch)], 60, r, 0)
                else:
                    page(sec, "More" if pi == 1 else "More %d" % pi, [P + k for k in ch], 60, r, pi)

    # ---- Arp / Global ------------------------------------------------------------------------------------------
    page("arp", "Arp/Seq", ["ArpSeq_Swing", "ArpSeq_RateType", "ArpSeq_RateUnSynced", "ArpSeq_AllRateSynced",
                            "ArpSeq_PolyRhythm", "ArpSeq_PlaybackMode", "ArpSeq_PitchScaleTranspose", "ArpSeq_RateSynced"],
         45, None, 0, step=1)
    for n in range(4):
        lay.put("global", "Macros", n, "Macro%d" % (n + 1), n, None)
    lay.put("global", "Macros", 4, "MasterVolume", 5, None)
    lay.put("global", "Macros", 5, "Master Tune", 6, None)
    lay.put("global", "Macros", 6, "Glide", 7, None)
    lay.put("global", "Macros", 7, "Legato", 8, None)
    for n, k in enumerate(["BendUp", "BendDown", "FX_BusSend_Volume", "FX_BusA_Volume", "FX_BusB_Volume",
                           "FX_BusA_Bypass", "FX_BusB_Bypass", "FX_BusSend_Bypass"]):
        lay.put("global", "Bend/Bus", n, k, 9, None)
    page("global", "FX", ["FX_Global_Bypass"], 70, None, 0)
    return lay


# Writable parameters intentionally left out of every section: multi-sample slot detail that does not fit the
# 7 sub-pages x 8 knobs budget of the Sample engine (Transpose/Fine/Pan/Loop-in-release of slots A-F; Gain is kept).
UNSECTIONED_WRITABLE_PATTERNS = [
    r"^Engine[12]_SampleGranularOsc_Slot[1-6]_(Transpose|Fine|Pan|LoopInRelease)$",
]


# ---------------------------------------------------------------------------------------------------------------------
# Modulation sources / destinations
# ---------------------------------------------------------------------------------------------------------------------

SOURCE_INFO = {  # token -> (label, color)
    "Env VCA": ("Env Amp", "env"), "Env 2": ("Env 2", "env"), "Env 3": ("Env 3", "env"),
    "LFO 1": ("LFO 1", "lfo"), "LFO 2": ("LFO 2", "lfo"), "LFO 3": ("LFO 3", "lfo"),
    "Func 1": ("Function 1", "func"), "Func 2": ("Function 2", "func"), "Func 3": ("Function 3", "func"),
    "Macro 1": ("Macro 1", "macro"), "Macro 2": ("Macro 2", "macro"), "Macro 3": ("Macro 3", "macro"),
    "Macro 4": ("Macro 4", "macro"),
    "Velo": ("Velocity", "key"), "AT": ("Aftertouch", "key"), "MW": ("Mod Wheel", "key"), "KBD": ("Key", "key"),
    "EXP": ("Expression", "key"),
    "Comb 1": ("Combinate 1", "comb"), "Comb 2": ("Combinate 2", "comb"), "Comb 3": ("Combinate 3", "comb"),
    # route tokens name the Random *slot*, whatever type that slot currently has
    "Turing": ("Random 1", "rand"), "S&H": ("Random 2", "rand"), "Binary": ("Random 3", "rand"),
    "Internal_Engine1ModOsc": ("Engine 1 Mod Osc", "internal"), "Internal_Engine2ModOsc": ("Engine 2 Mod Osc", "internal"),
    "Internal_Noise1Out": ("Noise 1 Out", "internal"), "Internal_Noise2Out": ("Noise 2 Out", "internal"),
    "Internal_Engine1Out": ("Engine 1 Out", "internal"), "Internal_Engine2Out": ("Engine 2 Out", "internal"),
    "Internal_Engine1": ("Engine 1", "internal"), "Internal_Engine2": ("Engine 2", "internal"),
}
SOURCE_ORDER = ["Macro 1", "Macro 2", "Macro 3", "Macro 4", "Velo", "AT", "MW", "KBD", "EXP", "Env VCA", "Env 2", "Env 3",
                "LFO 1", "LFO 2", "LFO 3", "Func 1", "Func 2", "Func 3", "Turing", "S&H", "Binary", "Comb 1", "Comb 2", "Comb 3",
                "Internal_Engine1ModOsc", "Internal_Engine2ModOsc", "Internal_Noise1Out", "Internal_Noise2Out",
                "Internal_Engine1Out", "Internal_Engine2Out", "Internal_Engine1", "Internal_Engine2"]


def norm(s):
    return re.sub(r"[^a-z0-9]", "", s.lower())


DEST_PREFIX = [(r"^AN(\d) ", r"Analog \1 "), (r"^WT(\d) ", r"Wavetable \1 "), (r"^SG(\d) ", r"Sample \1 "),
               (r"^HO(\d) ", r"Harmonic \1 "), (r"^MO(\d) ", r"Modal \1 "), (r"^LFO(\d) ", r"LFO \1 "),
               (r"^Function(\d) ", r"Function \1 "), (r"^Env (\d) ", r"Env \1 ")]
DEST_LABEL_FIX = {"HO2 ShepGain": "HO2 Shepard Gain"}  # Pigments' own display name is wrong
DEST_OVERRIDE = {  # token -> key (where the label cannot be matched by name)
    "LFO1 Rate": "LFO1_RateUnSynced", "LFO2 Rate": "LFO2_RateUnSynced", "LFO3 Rate": "LFO3_RateUnSynced",
    "LFO1 Phase": "LFO1_PhaseInit", "LFO2 Phase": "LFO2_PhaseInit", "LFO3 Phase": "LFO3_PhaseInit",
    "Env1 Attack": "Env1_Attack", "Env1 Attack Curve": "Env1_AttackCurve", "Env1 Decay": "Env1_Decay",
    "Env1 Decay Curve": "Env1_DecayCurve", "Env1 Sustain": "Env1_Sustain", "Env1 Release": "Env1_Release",
    "Engine1 Coarse": "Engine1_Coarse", "Engine1 Fine": "Engine1_Fine", "Engine2 Coarse": "Engine2_Coarse",
    "Engine2 Fine": "Engine2_Fine", "Engine1 Output": "FilterMix_Engine1FilterMix",
    "Engine2 Output": "FilterMix_Engine2FilterMix", "Engine1 Volume": "FilterMix_Engine1Volume",
    "Engine2 Volume": "FilterMix_Engine2Volume", "F1 Volume": "Filter1_Volume", "F2 Volume": "Filter2_Volume",
    "F1 Pan": "Filter1_Pan", "F2 Pan": "Filter2_Pan", "F1 FM Amount": "Filter1_FMAmount", "F2 FM Amount": "Filter2_FMAmount",
    "Filter Routing": "Filter_Routing", "Amp Mod Amount": "VCA_Amount", "Voice Pan": "VCA_Pan",
    "Send Level": "Voice_Send_Level", "Glide": "Glide", "FX Bus A Volume": "FX_BusA_Volume",
    "FX Bus B Volume": "FX_BusB_Volume", "FX Bus Send Volume": "FX_BusSend_Volume",
    "Arp/Seq PitchTranspose": "ArpSeq_PitchScaleTranspose",
    "SG1 Size": "Engine1_SampleGranularOsc_GrainSizeAbsolute", "SG2 Size": "Engine2_SampleGranularOsc_GrainSizeAbsolute",
    "Func 1 Rate": "Function1_RateUnSynced", "Func 2 Rate": "Function2_RateUnSynced", "Func 3 Rate": "Function3_RateUnSynced",
    "Func 1 Scale": "Function1_Scale", "Func 2 Scale": "Function2_Scale", "Func 3 Scale": "Function3_Scale",
    "Turing Rate": "RandTuring_RateUnSynced", "S&H Rate": "RandSnH_RateUnSynced", "Binary Rate": "RandBinary_RateUnSynced",
    "S&H Rise": "RandSnH_RiseTime", "S&H Fall": "RandSnH_FallTime", "S&H Source": None,
    "Turing Flip": "RandTuring_Flip", "Turing Length": "RandTuring_Bits", "Binary Proba": "RandBinary_Probability",
    "Binary Correl": "RandBinary_Correlation", "Combinate 1 Amount": "Combinate1_Amount",
    "Combinate 2 Amount": "Combinate2_Amount", "Combinate 3 Amount": "Combinate3_Amount",
    # Pigments labels this one "HO1 Shepard Gain" (sic), which would match Engine 1.
    "HO1 ShepGain": "Engine1_HarmonicOsc_ShepGain", "HO2 ShepGain": "Engine2_HarmonicOsc_ShepGain",
    "UT Osc Coarse": "Utility_Osc_Coarse", "UT Osc Fine": "Utility_Osc_Fine", "UT Osc Width": "Utility_Osc_PW",
    "UT Noise1 Coarse": "Utility_Noise1_Coarse", "UT Noise2 Coarse": "Utility_Noise2_Coarse",
    "UT Noise1 Filter": "Utility_Noise1_Filter", "UT Noise2 Filter": "Utility_Noise2_Filter",
    "UT Noise1 Volume": "FilterMix_UtilityN1Volume", "UT Noise2 Volume": "FilterMix_UtilityN2Volume",
    "UT Osc Volume": "FilterMix_UtilitySOVolume",
    "UT Noise1 Output": "FilterMix_UtilityN1FilterMix", "UT Noise2 Output": "FilterMix_UtilityN2FilterMix",
    "UT Osc Output": "FilterMix_UtilitySOFilterMix",
    "Env Follower 1 Gain": None, "Env Follower 2 Gain": None, "Env Follower 3 Gain": None,
}
for _n in (1, 2, 3):
    DEST_OVERRIDE["LFO%d Smooth" % _n] = "LFO%d_Smooth" % _n
    DEST_OVERRIDE["LFO%d KeyTrack" % _n] = "LFO%d_KbTrackingAmount" % _n
    DEST_OVERRIDE["LFO%d Fade" % _n] = "LFO%d_Fade" % _n
for _k, _n in ((1, "1"), (2, "2")):
    DEST_OVERRIDE["F%s Cutoff" % _k] = "Filter%s_Cutoff" % _k
    DEST_OVERRIDE["F%s Resonance" % _k] = "Filter%s_Resonance" % _k


MODAL_DEST = {"Reso Out Gain": "ResoOutGain", "Mallet Stiffness": "CollisionExciter_Mallet_Stiffness",
              "Mallet Tone": "CollisionExciter_Mallet_Tone", "Mallet Attack": "CollisionExciter_Mallet_Attack",
              "Transient Tune": "CollisionExciter_Simpler_Coarse", "Noise Volume": "NoiseExciter_Volume",
              "Noise LP": "NoiseExciter_LP", "Noise HP": "NoiseExciter_HP", "Noise Density": "NoiseExciter_SampleHold_Density",
              "Grain Density": "NoiseExciter_SampleGranularOsc_GranularPhaseHelper_RateUnSynced",
              "Grain Tune": "NoiseExciter_SampleGranularOsc_Coarse", "Stereo Width": "Spread",
              "Collision Volume": "CollisionExciter_Volume", "Collision LP": "CollisionExciter_LP",
              "Collision HP": "CollisionExciter_HP", "Decay": "Decay", "Damping": "Brilliance", "Volume F0": "BassF0Level",
              "Duo Saw Detune": "DuoSawDetune", "Partials Number": "PartialsNb"}
FILTER_DEST = {"Comb Freq": "CombFilter_Freq", "Comb Gain": "CombFilter_Gain", "DampingFreq": "CombFilter_DampingFreq",
               "AllPassFreq": "CombFilter_AllPassFreq", "MultiMode Drive": "MultiModeBiquad_Waveshaper_Drive",
               "Cluster Spread": "MultiPeakFilter_Spread", "LowPassGate Level Offset": "LowPassGate_LevelOffset",
               "Lofi Downsample Freq": "LofiFilter_DownSampleFreq", "Lofi Jitter": "LofiFilter_Jitter",
               "Lofi PreFilter": "LofiFilter_PreFilterOn", "Lofi PostFilter": "LofiFilter_PostFilterOn"}


def dest_key_guess(token):
    """Archive key for destination tokens that follow the engine/filter key naming (WT1 FoldAmount -> Engine1_WTOsc_FoldAmount)."""
    m = re.match(r"^(WT|VA|SG|HO|MO)(\d) (.+)$", token)
    if m:
        kind, e, rest = m.groups()
        if kind == "MO":
            return "Engine%s_ModalEngine_%s" % (e, MODAL_DEST[rest]) if rest in MODAL_DEST else None
        block = {"WT": "WTOsc", "VA": "VA3Osc", "SG": "SampleGranularOsc", "HO": "HarmonicOsc"}[kind]
        rest = {"ModVolume": "ModOscVolume"}.get(rest, rest)
        if kind == "HO" and rest == "MainVolume":
            rest = "Volume"
        return "Engine%s_%s_%s" % (e, block, rest.replace(" ", ""))
    m = re.match(r"^F(\d) (.+)$", token)
    if m and m.group(2) in FILTER_DEST:
        return "Filter%s_%s" % (m.group(1), FILTER_DEST[m.group(2)])
    m = re.match(r"^S&H(\d) (Rise|Fall)$", token)
    if m:
        return "RandSnH%s_%sTime" % (m.group(1), m.group(2) + ("" if m.group(2) == "Rise" else ""))
    m = re.match(r"^Binary(\d) Proba$", token)
    if m:
        return "RandBinary%s_Probability" % m.group(1)
    return {"Arp/Seq Rate": "ArpSeq_RateUnSynced"}.get(token)


# Destination tokens that preset archives still use but Pigments.xml's ModDest lists no longer carry (the list renamed
# them "... REMOVED" and added the engine-independent Engine<k> Coarse/Fine). Found by scanning every factory
# archive; each one is resolved to the parameter that took over its job.
LEGACY_DEST = {}
for _e in (1, 2):
    for _kind in ("WT", "VA", "SG"):
        LEGACY_DEST["%s%d Coarse" % (_kind, _e)] = "Engine%d_Coarse" % _e
        LEGACY_DEST["%s%d Fine" % (_kind, _e)] = "Engine%d_Fine" % _e
    LEGACY_DEST["VA%d Coarse Tune" % _e] = "Engine%d_Coarse" % _e
    LEGACY_DEST["VA%d Fine Tune" % _e] = "Engine%d_Fine" % _e
    LEGACY_DEST["SG%d Size" % _e] = "Engine%d_SampleGranularOsc_GrainSizeAbsolute" % _e  # best guess: the ms grain size
LEGACY_DEST.update({"WT1 FreqCoeff": None, "VA1 Tune": None, "F1 Wavefolder Drive": None})


def fx_mod_params(resources, params):
    """FX<k> Mod<N> destinations mean a different parameter for every effect type. The effect panels in
    gui_xml/fx/*.xml bind knob and highlight: param="FX${FX_IDX}_<key>" highlight-param="Highlight_FX${FX_IDX} Mod<N>".
    Returns {N: {fx type name: [key suffix, ...]}} (a type with several candidates for one N is ambiguous)."""
    by_key = {p["key"]: p for p in params if p["key"]}
    out = collections.defaultdict(lambda: collections.defaultdict(list))
    gui_dir = os.path.join(resources, "gui_xml")
    if not os.path.isdir(os.path.join(gui_dir, "fx")):
        return out
    # The effect panels first; the Play view's single mod knob per effect only fills (type, N) pairs they leave open.
    files = [os.path.join("fx", n) for n in sorted(os.listdir(os.path.join(gui_dir, "fx"))) if n.endswith(".xml")]
    files.append("view_play.xml")
    for fi, name in enumerate(files):
        if not os.path.exists(os.path.join(gui_dir, name)):
            continue
        text = open(os.path.join(gui_dir, name), encoding="utf8").read()
        panel = collections.defaultdict(lambda: collections.defaultdict(list))
        for tag in re.findall(r"<[^<>]*highlight-param=\"Highlight_FX\$\{FX_IDX\} Mod\d\"[^<>]*>", text):
            pm = re.search(r'\bparam="FX\$\{FX_IDX\}_([^"]+)"', tag)
            hm = re.search(r'highlight-param="Highlight_FX\$\{FX_IDX\} Mod(\d)"', tag)
            p = by_key.get("FX1_" + pm.group(1)) if pm else None
            if not p or not p["requires"]:
                continue
            for t in p["requires"]["types"]:
                if pm.group(1) not in panel[int(hm.group(1))][t]:
                    panel[int(hm.group(1))][t].append(pm.group(1))
        for n, types in panel.items():
            for t, keys in types.items():
                if name == "view_play.xml" and t in out[n]:
                    continue
                for k in keys:
                    if k not in out[n][t]:
                        out[n][t].append(k)
    return out


def mod_destinations(xml, params, resources=None):
    tokens = xml.flat("ModDestNameList")
    labels = xml.flat("ModDestDisplayNameList")
    assert len(tokens) == len(labels)
    by_key = {p["key"]: p for p in params if p["key"]}
    by_id = {p["id"]: p for p in params}
    by_norm = collections.defaultdict(set)
    for p in params:
        if p["key"]:
            by_norm[norm(p["name"])].add(p["id"])
    out = []
    for t, label in zip(tokens, labels):
        pid = None
        if t in DEST_OVERRIDE:
            k = DEST_OVERRIDE[t]
            pid = by_key[k]["id"] if k else None
            if pid is not None and not by_id[pid]["writable"]:
                pid = None  # REMOVED legacy destinations keep their token but have nothing to write
        else:
            cands = {label}
            for pat, rep in DEST_PREFIX:
                if re.match(pat, label):
                    cands.add(re.sub(pat, rep, label))
            ids = set()
            for c in cands:
                ids |= by_norm.get(norm(c), set())
            writable = {i for i in ids if by_id[i]["writable"]}
            if len(writable) == 1:
                pid = next(iter(writable))
            else:
                guess = by_key.get(dest_key_guess(t) or "")
                if guess and guess["writable"]:
                    pid = guess["id"]
        out.append({"token": t, "label": DEST_LABEL_FIX.get(t, label), "paramId": pid})
    have = {d["token"] for d in out}
    for t, k in sorted(LEGACY_DEST.items()):
        if t not in have:
            out.append({"token": t, "label": t, "paramId": by_key[k]["id"] if k else None})
    # FX<k> Mod<N>: type-dependent, so paramId stays null and paramIdByType (additive key) lists the parameter per type.
    fxmod = fx_mod_params(resources, params) if resources else {}
    for d in out:
        m = re.match(r"^FX(\d) Mod(\d)$", d["token"])
        if m and int(m.group(2)) in fxmod:
            slot = m.group(1)
            by_type = {}
            for t, keys in sorted(fxmod[int(m.group(2))].items()):
                if len(keys) == 1 and ("FX%s_%s" % (slot, keys[0])) in by_key:
                    by_type[t] = by_key["FX%s_%s" % (slot, keys[0])]["id"]
            if by_type:
                d["paramIdByType"] = by_type
    return out


# ---------------------------------------------------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------------------------------------------------


def dump_catalog(cat):
    """One param / list entry per line (keeps diffs and reviews sane)."""
    def line(o):
        o = {k: v for k, v in o.items() if v is not None and not (k == "writable" and v is True)}
        return json.dumps(o, ensure_ascii=False, separators=(", ", ": "))

    out = ["{"]
    out.append('  "pigmentsVersion": %s,' % json.dumps(cat["pigmentsVersion"]))
    out.append('  "sections": [')
    out.append(",\n".join("    " + line(s) for s in cat["sections"]))
    out.append("  ],")
    out.append('  "enums": {')
    parts = []
    for k, v in cat["enums"].items():
        parts.append('    %s: [\n%s\n    ]' % (json.dumps(k), ",\n".join("      " + line(e) for e in v)))
    out.append(",\n".join(parts))
    out.append("  },")
    out.append('  "enumVersions": {')
    parts = []
    for k, v in cat["enumVersions"].items():
        parts.append('    %s: [\n%s\n    ]' % (json.dumps(k), ",\n".join("      " + line(e) for e in v)))
    out.append(",\n".join(parts))
    out.append("  },")
    for name in ("modSources", "modDestinations", "params"):
        out.append('  "%s": [' % name)
        out.append(",\n".join("    " + line(e) for e in cat[name]))
        out.append("  ]" + ("," if name != "params" else ""))
    out.append("}")
    return "\n".join(out) + "\n"


def main(argv):
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--resources", default=DEFAULT_RESOURCES)
    ap.add_argument("--au-dump", required=True, help="JSON written by scripts/dump-pigments-params.swift")
    ap.add_argument("--pigments-bundle", default=DEFAULT_BUNDLE)
    ap.add_argument("--out", default=DEFAULT_OUT)
    ap.add_argument("--verify-nks", metavar="DIR", help="scan factory *.nksf archives and print a report (no catalog written)")
    args = ap.parse_args(argv)

    ref, ref_mods = load_reference(args.resources)
    xml = PigmentsXML(args.resources)
    au = {a["address"]: a for a in json.load(open(args.au_dump))}
    expansion = xml.expand_vst()

    info = plistlib.load(open(os.path.join(args.pigments_bundle, "Contents/Info.plist"), "rb"))
    version = info["CFBundleShortVersionString"].strip()

    # Index == ParamID agreement check (Reference vs AU names, renames aside) and expansion vs AU for the tail.
    assert len(ref) >= REFERENCE_LIMIT
    for addr in range(len(expansion)):
        assert addr in au, "AU dump has no parameter %d" % addr

    params = build_params(ref, au, expansion)

    engine_levels = enum_levels(xml, xml.versioned_lists("Engine"))
    filter_levels = enum_levels(xml, xml.versioned_lists("Filter"))
    fx_levels = enum_levels(xml, xml.versioned_lists("FX"))
    random_levels = enum_levels(xml, xml.random_lists())

    wave_levels = enum_levels(xml, xml.versioned_lists("VA3Osc", "Osc1Wave"))

    def current(levels, kind):
        items = levels[-1][1]
        return [{"name": n, "value": encode(items, n)} for n in items]

    enums = {
        "engineTypes": current(engine_levels, "engine"),
        "filterTypes": current(filter_levels, "filter"),
        "fxTypes": current(fx_levels, "fx"),
        "randomTypes": current(random_levels, "random"),
        "analogWaves": current(wave_levels, "wave"),
    }
    xml_enums = {"filterTypes": [e["name"] for e in enums["filterTypes"]], "fxTypes": [e["name"] for e in enums["fxTypes"]],
                 "randomTypes": [e["name"] for e in enums["randomTypes"]]}
    enum_versions = {
        k: [{"since": since, "items": items} for since, items in lv]
        for k, lv in (("engineTypes", engine_levels), ("filterTypes", filter_levels), ("fxTypes", fx_levels),
                      ("randomTypes", random_levels), ("analogWaves", wave_levels))
    }

    lay = build_layout(params, xml_enums)
    for p in params:
        if p["writable"] and p["section"] is None:
            if not any(re.match(pat, p["key"]) for pat in UNSECTIONED_WRITABLE_PATTERNS):
                raise SystemExit("writable parameter without section: %d %s %r" % (p["id"], p["key"], p["name"]))

    # Catalog order: sectioned parameters by (section, sub-page creation rank, order), the rest by ParamID. The Swift
    # reader numbers a section's sub-pages by first appearance in this array.
    sec_index = {i: n for n, (i, _, _) in enumerate(SECTIONS)}
    params.sort(key=lambda p: (0, sec_index[p["section"]], lay.rank[(p["section"], p["subpage"])], p["order"], p["id"])
                if p["section"] else (1, 0, 0, 0, p["id"]))

    sources = [{"token": t, "label": SOURCE_INFO[t][0], "color": SOURCE_INFO[t][1]} for t in SOURCE_ORDER]
    catalog = {
        "pigmentsVersion": version,
        "sections": [{"id": i, "title": t, "group": g} for i, t, g in SECTIONS],
        "enums": enums,
        "enumVersions": enum_versions,
        "modSources": sources,
        "modDestinations": mod_destinations(xml, params, args.resources),
        "params": params,
    }

    if args.verify_nks:
        with tempfile.TemporaryDirectory() as tmp:
            catalog_path = os.path.join(tmp, "catalog.json")
            refs_path = os.path.join(tmp, "reference-routes.json")
            with open(catalog_path, "w", encoding="utf8") as f:
                f.write(dump_catalog(catalog))
            with open(refs_path, "w", encoding="utf8") as f:
                json.dump(ref_mods, f)
            subprocess.run(["swift", "run", "--package-path", REPO, "-c", "release", "MK3LiveHost",
                            "--pigments-tool", "verify", "--catalog", catalog_path, "--reference-routes", refs_path,
                            "--nks-dir", os.path.abspath(args.verify_nks)], check=True)
        return 0

    os.makedirs(os.path.dirname(args.out), exist_ok=True)
    with open(args.out, "w", encoding="utf8") as f:
        f.write(dump_catalog(catalog))
    sectioned = sum(1 for p in params if p["section"])
    print("wrote %s: %d params (%d writable, %d in sections), %d destinations" % (
        args.out, len(params), sum(1 for p in params if p["writable"]), sectioned, len(catalog["modDestinations"])))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
