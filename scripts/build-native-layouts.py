#!/usr/bin/env python3
"""Build mac/NativeSynthKit/Resources/layouts.json from Live's own parameter tables (live-params.json).

Wavetable and Drift are laid out by hand here: sections with up to seven pages, Structure menus of their quantized
choices and LOM properties, drawings, the modulation SAMPLING edits, and what VARIATION leaves alone. Every other synth
starts from Ableton's own banks (one page each, "Main" first) and gets hand-written menus and drawings on top. Meld's
parameter names aren't in Live's tables, so its sections are filled at runtime by name prefix.

Any parameter a layout doesn't place still gets a knob: the host appends "More" pages for it (NativeLayoutBinder).
Run after scripts/extract-live-device-params.py; check that names exist with `--check`.
"""
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "Tests/NativeSynthKitTests/live-params.json"
TARGET = ROOT / "mac/NativeSynthKit/Resources/layouts.json"

TITLES = dict(json.loads((ROOT / "live/MK3Live/instruments.json").read_text())["synths"])

# Names VARIATION never moves on any synth: levels, tuning, switches, voice settings.
COMMON_KEEP = [r"^Volume$", r"Transp", r"\bOn\b", r"On/Off", r"^Transpose$", r"Oct\b", r"Octave", r"Semi", r"Voice",
               r"Glide", r"Legato", r"Retrig", r"Sync", r"Mode$", r"^Device On$"]


def page(title, *params):
    params = list(params) + [None] * (8 - len(params))
    return {"title": title, "params": params[:8]}


def env(kind, prefix, a="Attack", d="Decay", s="Sustain", r="Release"):
    return {"kind": "envelope", "params": {"attack": prefix + a, "decay": prefix + d, "sustain": prefix + s,
                                           "release": prefix + r}}


WAVETABLE = {
    "mod": "wavetable",
    "keep": [r"Category", r"Table", r"Effect Type", r"Pitch$", r"Unison Mode", r"Mono On", r"Loop Mode"],
    "sections": [
        {"id": "osc1", "title": "Osc 1", "group": "Oscillators", "pages": [
            page("Wave", "Osc 1 Pos", "Osc 1 Effect 1", "Osc 1 Effect 2", "Osc 1 Gain", "Osc 1 Transp", "Osc 1 Detune",
                 "Osc 1 Pan", "Osc 1 On"),
            page("Pitch", "Osc 1 Pitch", "Osc 1 Transp", "Osc 1 Detune")],
         "menu": [{"title": "Category", "param": "Osc 1 Category"},
                  {"title": "Wavetable", "param": "Osc 1 Table", "audition": True},
                  {"title": "Effect", "param": "Osc 1 Effect Type"}],
         "drawing": {"kind": "bars", "bars": ["Osc 1 Pos", "Osc 1 Effect 1", "Osc 1 Effect 2", "Osc 1 Gain"]}},
        {"id": "osc2", "title": "Osc 2", "group": "Oscillators", "pages": [
            page("Wave", "Osc 2 Pos", "Osc 2 Effect 1", "Osc 2 Effect 2", "Osc 2 Gain", "Osc 2 Transp", "Osc 2 Detune",
                 "Osc 2 Pan", "Osc 2 On"),
            page("Pitch", "Osc 2 Pitch", "Osc 2 Transp", "Osc 2 Detune")],
         "menu": [{"title": "Category", "param": "Osc 2 Category"},
                  {"title": "Wavetable", "param": "Osc 2 Table", "audition": True},
                  {"title": "Effect", "param": "Osc 2 Effect Type"}],
         "drawing": {"kind": "bars", "bars": ["Osc 2 Pos", "Osc 2 Effect 1", "Osc 2 Effect 2", "Osc 2 Gain"]}},
        {"id": "sub", "title": "Sub", "group": "Oscillators", "pages": [
            page("Sub", "Sub Gain", "Sub Tone", "Sub Transpose", "Sub On")]},
        {"id": "flt1", "title": "Filter 1", "group": "Filters", "pages": [
            page("Filter", "Flt 1 Freq", "Flt 1 Res", "Flt 1 Drive", "Flt 1 Morph", "Flt 1 Type", "Flt 1 Slope",
                 "Flt 1 LP/HP", "Flt 1 On")],
         "menu": [{"title": "Type", "param": "Flt 1 Type"}, {"title": "Slope", "param": "Flt 1 Slope"},
                  {"title": "Circuit", "param": "Flt 1 LP/HP"}, {"title": "BP/NO/MO", "param": "Flt 1 BP/NO/MO"},
                  {"title": "Routing", "prop": "filter_routing"}],
         "drawing": {"kind": "filter", "params": {"cutoff": "Flt 1 Freq", "resonance": "Flt 1 Res", "type": "Flt 1 Type"}}},
        {"id": "flt2", "title": "Filter 2", "group": "Filters", "pages": [
            page("Filter", "Flt 2 Freq", "Flt 2 Res", "Flt 2 Drive", "Flt 2 Morph", "Flt 2 Type", "Flt 2 Slope",
                 "Flt 2 LP/HP", "Flt 2 On")],
         "menu": [{"title": "Type", "param": "Flt 2 Type"}, {"title": "Slope", "param": "Flt 2 Slope"},
                  {"title": "Circuit", "param": "Flt 2 LP/HP"}, {"title": "BP/NO/MO", "param": "Flt 2 BP/NO/MO"},
                  {"title": "Routing", "prop": "filter_routing"}],
         "drawing": {"kind": "filter", "params": {"cutoff": "Flt 2 Freq", "resonance": "Flt 2 Res", "type": "Flt 2 Type"}}},
        {"id": "amp", "title": "Amp", "group": "Envelopes", "pages": [
            page("ADSR", "Amp Attack", "Amp Decay", "Amp Sustain", "Amp Release", "Amp A Slope", "Amp D Slope",
                 "Amp R Slope", "Amp Loop Mode")],
         "menu": [{"title": "Loop", "param": "Amp Loop Mode"}], "drawing": env("envelope", "Amp ")},
        {"id": "env2", "title": "Env 2", "group": "Envelopes", "pages": [
            page("ADSR", "Env 2 Attack", "Env 2 Decay", "Env 2 Sustain", "Env 2 Release", "Env 2 A Slope",
                 "Env 2 D Slope", "Env 2 R Slope", "Env 2 Loop Mode")],
         "menu": [{"title": "Loop", "param": "Env 2 Loop Mode"}], "drawing": env("envelope", "Env 2 ")},
        {"id": "env3", "title": "Env 3", "group": "Envelopes", "pages": [
            page("ADSR", "Env 3 Attack", "Env 3 Decay", "Env 3 Sustain", "Env 3 Release", "Env 3 A Slope",
                 "Env 3 D Slope", "Env 3 R Slope", "Env 3 Loop Mode")],
         "menu": [{"title": "Loop", "param": "Env 3 Loop Mode"}], "drawing": env("envelope", "Env 3 ")},
        {"id": "lfo1", "title": "LFO 1", "group": "LFOs", "pages": [
            page("LFO", "LFO 1 Rate", "LFO 1 Amount", "LFO 1 Shaping", "LFO 1 Phase Offset", "LFO 1 Attack Time",
                 "LFO 1 S. Rate", "LFO 1 Sync", "LFO 1 Retrigger")],
         "menu": [{"title": "Shape", "param": "LFO 1 Shape"}, {"title": "Sync", "param": "LFO 1 Sync"}],
         "drawing": {"kind": "lfo", "params": {"shape": "LFO 1 Shape", "rate": "LFO 1 Rate", "amount": "LFO 1 Amount"}}},
        {"id": "lfo2", "title": "LFO 2", "group": "LFOs", "pages": [
            page("LFO", "LFO 2 Rate", "LFO 2 Amount", "LFO 2 Shaping", "LFO 2 Phase Offset", "LFO 2 Attack Time",
                 "LFO 2 S. Rate", "LFO 2 Sync", "LFO 2 Retrigger")],
         "menu": [{"title": "Shape", "param": "LFO 2 Shape"}, {"title": "Sync", "param": "LFO 2 Sync"}],
         "drawing": {"kind": "lfo", "params": {"shape": "LFO 2 Shape", "rate": "LFO 2 Rate", "amount": "LFO 2 Amount"}}},
        {"id": "matrix", "title": "Matrix", "group": "LFOs", "pages": [
            page("Matrix", "Global Mod Amount", "Time")], "drawing": {"kind": "matrix"}},
        {"id": "global", "title": "Global", "group": "Global", "pages": [
            page("Voice", "Unison Amount", "Glide", "Transpose", "Time", "Global Mod Amount", "Volume", "Unison Mode",
                 "Mono On")],
         "menu": [{"title": "Unison", "param": "Unison Mode"}, {"title": "Mono", "param": "Mono On"},
                  {"title": "Poly voices", "prop": "poly_voices"}, {"title": "Unison voices", "prop": "unison_voice_count"}]},
    ],
}

DRIFT = {
    "mod": "drift",
    "keep": [r"Wave$", r"Mod Src", r"Mod Source", r"Mod Dest", r"LP Type", r"Time Mode", r"Flt On", r"Cyc On"],
    "sections": [
        {"id": "osc1", "title": "Osc 1", "group": "Oscillators", "pages": [
            page("Osc 1", "Osc 1 Shape", "Osc 1 Shape Mod Amt", "Osc 1 Gain", "Osc 1 Oct", "Osc 1 Wave", "Osc 1 Flt On",
                 "Shape Mod Src", "Osc Retrig On")],
         "menu": [{"title": "Wave", "param": "Osc 1 Wave"}, {"title": "Shape mod", "param": "Shape Mod Src"}],
         "drawing": {"kind": "bars", "bars": ["Osc 1 Shape", "Osc 1 Shape Mod Amt", "Osc 1 Gain"]}},
        {"id": "osc2", "title": "Osc 2", "group": "Oscillators", "pages": [
            page("Osc 2", "Osc 2 Detune", "Osc 2 Shape", "Osc 2 Gain", "Osc 2 Oct", "Osc 2 Wave", "Osc 2 Flt On")],
         "menu": [{"title": "Wave", "param": "Osc 2 Wave"}],
         "drawing": {"kind": "bars", "bars": ["Osc 2 Detune", "Osc 2 Shape", "Osc 2 Gain"]}},
        {"id": "noise", "title": "Noise", "group": "Oscillators", "pages": [
            page("Noise", "Noise Gain", "Noise On", "Pitch Mod Amt 1", "Pitch Mod Amt 2", "Pitch Mod Src 1",
                 "Pitch Mod Src 2")],
         "menu": [{"title": "Pitch mod 1", "param": "Pitch Mod Src 1"}, {"title": "Pitch mod 2", "param": "Pitch Mod Src 2"}]},
        {"id": "filter", "title": "Filter", "group": "Filter", "pages": [
            page("Filter", "LP Freq", "LP Res", "HP Freq", "Key > LPF", "LP Mod Amt 1", "LP Mod Amt 2", "LP Type"),
            page("Mod", "LP Mod Src 1", "LP Mod Amt 1", "LP Mod Src 2", "LP Mod Amt 2")],
         "menu": [{"title": "Type", "param": "LP Type"}, {"title": "Mod 1", "param": "LP Mod Src 1"},
                  {"title": "Mod 2", "param": "LP Mod Src 2"}],
         "drawing": {"kind": "filter", "params": {"cutoff": "LP Freq", "resonance": "LP Res", "type": "LP Type"}}},
        {"id": "env1", "title": "Env 1", "group": "Envelopes", "pages": [
            page("Amp", "Env 1 Attack", "Env 1 Decay", "Env 1 Sustain", "Env 1 Release", "Vel > Vol")],
         "drawing": env("envelope", "Env 1 ")},
        {"id": "env2", "title": "Env 2", "group": "Envelopes", "pages": [
            page("ADSR", "Env 2 Attack", "Env 2 Decay", "Env 2 Sustain", "Env 2 Release", "Env 2 Cyc On"),
            page("Cycling", "Cyc Env Rate", "Cyc Env Tilt", "Cyc Env Hold", "Cyc Env Time", "Cyc Env Ratio",
                 "Cyc Env Synced", "Cyc Env Time Mode")],
         "menu": [{"title": "Cycling", "param": "Env 2 Cyc On"}, {"title": "Time mode", "param": "Cyc Env Time Mode"}],
         "drawing": env("envelope", "Env 2 ")},
        {"id": "lfo", "title": "LFO", "group": "Modulation", "pages": [
            page("LFO", "LFO Rate", "LFO Amt", "LFO Mod Amt", "LFO Time", "LFO Ratio", "LFO Synced", "LFO Retrig On",
                 "LFO Wave")],
         "menu": [{"title": "Wave", "param": "LFO Wave"}, {"title": "Time mode", "param": "LFO Time Mode"},
                  {"title": "Amount mod", "param": "LFO Mod Src"}],
         "drawing": {"kind": "lfo", "params": {"shape": "LFO Wave", "rate": "LFO Rate", "amount": "LFO Amt"}}},
        {"id": "matrix", "title": "Matrix", "group": "Modulation", "pages": [
            page("Slots", "Mod Matrix Amt 1", "Mod Matrix Amt 2", "Mod Matrix Amt 3", None, "Mod Source 1",
                 "Mod Source 2", "Mod Source 3"),
            page("Targets", "Mod Dest 1", "Mod Dest 2", "Mod Dest 3")],
         "menu": [{"title": "Source 1", "param": "Mod Source 1"}, {"title": "Target 1", "param": "Mod Dest 1"},
                  {"title": "Source 2", "param": "Mod Source 2"}, {"title": "Target 2", "param": "Mod Dest 2"},
                  {"title": "Source 3", "param": "Mod Source 3"}, {"title": "Target 3", "param": "Mod Dest 3"}],
         "drawing": {"kind": "matrix"}},
        {"id": "global", "title": "Global", "group": "Global", "pages": [
            page("Voice", "Drift", "Thickness", "Spread", "Strength", "Glide Time", "Transpose", "Volume", "Legato On"),
            page("Voices", "Voice Mode", "Voice Count")],
         "menu": [{"title": "Mode", "param": "Voice Mode"}, {"title": "Voices", "param": "Voice Count"}]},
    ],
}

MELD = {
    "keep": [r"Type", r"Engine.*On", r"Voices"],
    "sections": [
        {"id": "a_osc", "title": "Osc A", "group": "Engine A", "match": r"^(A Osc|MeldVoice_EngineA_Osc)"},
        {"id": "a_flt", "title": "Filter A", "group": "Engine A", "match": r"^(A Filter|A Flt|MeldVoice_EngineA_Filter)"},
        {"id": "a_env", "title": "Env A", "group": "Engine A", "match": r"^(A (Amp|Env|Mod Env)|MeldVoice_EngineA_.*Env)"},
        {"id": "a_lfo", "title": "LFO A", "group": "Engine A", "match": r"^(A LFO|MeldVoice_EngineA_.*LFO)"},
        {"id": "a_more", "title": "More A", "group": "Engine A", "match": r"^(A |MeldVoice_EngineA)"},
        {"id": "b_osc", "title": "Osc B", "group": "Engine B", "match": r"^(B Osc|MeldVoice_EngineB_Osc)"},
        {"id": "b_flt", "title": "Filter B", "group": "Engine B", "match": r"^(B Filter|B Flt|MeldVoice_EngineB_Filter)"},
        {"id": "b_env", "title": "Env B", "group": "Engine B", "match": r"^(B (Amp|Env|Mod Env)|MeldVoice_EngineB_.*Env)"},
        {"id": "b_lfo", "title": "LFO B", "group": "Engine B", "match": r"^(B LFO|MeldVoice_EngineB_.*LFO)"},
        {"id": "b_more", "title": "More B", "group": "Engine B", "match": r"^(B |MeldVoice_EngineB)"},
        {"id": "global", "title": "Global", "group": "Global", "match": r".",
         "menu": [{"title": "Engine", "prop": "selected_engine"}, {"title": "Voicing", "prop": "mono_poly"},
                  {"title": "Poly voices", "prop": "poly_voices"}, {"title": "Stack voices", "prop": "unison_voices"}]},
    ],
}

# Menus, drawings and visibility added to sections built from Ableton's banks (by bank title).
EXTRAS = {
    "Operator": {
        "Main": {"menu": [{"title": "Algorithm", "param": "Algorithm"}], "drawing": {"kind": "algorithm", "params": {"algorithm": "Algorithm"}}},
        "Oscillator A": {"menu": [{"title": "Wave", "param": "Osc-A Wave"}, {"title": "Fixed", "param": "A Fix On "}],
                         "drawing": env("envelope", "Ae ")},
        "Oscillator B": {"menu": [{"title": "Wave", "param": "Osc-B Wave"}, {"title": "Fixed", "param": "B Fix On "}],
                         "drawing": env("envelope", "Be ")},
        "Oscillator C": {"menu": [{"title": "Wave", "param": "Osc-C Wave"}, {"title": "Fixed", "param": "C Fix On "}],
                         "drawing": env("envelope", "Ce ")},
        "Oscillator D": {"menu": [{"title": "Wave", "param": "Osc-D Wave"}, {"title": "Fixed", "param": "D Fix On "}],
                         "drawing": env("envelope", "De ")},
        "LFO": {"menu": [{"title": "Wave", "param": "LFO Type"}, {"title": "Range", "param": "LFO Range"}]},
        "Filter": {"menu": [{"title": "Type", "param": "Filter Type"}],
                   "drawing": {"kind": "filter", "params": {"cutoff": "Filter Freq", "resonance": "Filter Res", "type": "Filter Type"}}},
    },
    "UltraAnalog": {
        "Oscillators": {"menu": [{"title": "Osc 1 shape", "param": "OSC1 Shape"}, {"title": "Osc 2 shape", "param": "OSC2 Shape"}]},
        "Filters": {"menu": [{"title": "F1 type", "param": "F1 Type"}, {"title": "F2 type", "param": "F2 Type"}],
                    "drawing": {"kind": "filter", "params": {"cutoff": "F1 Freq", "resonance": "F1 Resonance", "type": "F1 Type"}}},
        "Filter Envelopes": {"drawing": env("envelope", "FEG1 ", r="Rel")},
        "Volume Envelopes": {"drawing": env("envelope", "AEG1 ", r="Rel")},
    },
    "Collision": {"Main": {"menu": [{"title": "Res 1 type", "param": "Res 1 Type"}]}},
    "StringStudio": {"Main": {"menu": [{"title": "Exciter", "param": "Exciter Type"}, {"title": "Filter", "param": "Filter Type"}]}},
    "OriginalSimpler": {
        "Main": {"menu": [{"title": "Playback", "param": "Mode"}, {"title": "Warp", "param": "Warp"},
                          {"title": "Warp mode", "param": "Warp Mode"}, {"title": "Retrigger", "prop": "retrigger"},
                          {"title": "Crop", "action": "crop"}, {"title": "Reverse", "action": "reverse"},
                          {"title": "Warp ×2", "action": "warp_double"}, {"title": "Warp ÷2", "action": "warp_half"}]},
        "Amplitude": {"drawing": env("envelope", "Ve ")},
        "Filter": {"menu": [{"title": "Type", "param": "Filter Type"}],
                   "drawing": {"kind": "filter", "params": {"cutoff": "Filter Freq", "resonance": "Filter Res", "type": "Filter Type"}}},
        "LFO": {"menu": [{"title": "Wave", "param": "L Wave"}]},
    },
    "DrumCell": {
        "Main": {"menu": [{"title": "Env mode", "param": "Env Mode"}]},
        "Filter + FXs": {"menu": [{"title": "Filter", "param": "Filter Type"}, {"title": "FX", "param": "FX Type"}]},
    },
}

# Simpler's slice controls make sense only while it's slicing.
SIMPLER_SLICE = {"id": "slice", "title": "Slice", "group": "Sample", "match": r"^(Slice|Sensitivity|Division)",
                 "menu": [{"title": "Slice by", "param": "Slice by"}, {"title": "Style", "param": "Slice Style"}],
                 "showWhen": {"param": "Mode", "values": ["Slic"]}}


def slug(title):
    return "".join(c if c.isalnum() else "_" for c in title.lower()).strip("_")


def from_banks(cls, banks):
    sections = []
    extras = EXTRAS.get(cls, {})
    for bank in banks:
        params = [p if isinstance(p, str) and not p.startswith("<") else None for p in bank["params"]]
        if not any(params):
            continue
        section = {"id": slug(bank["title"]), "title": bank["title"][:12], "group": "Synth" if bank["title"] != "Main" else "Main",
                   "pages": [page(bank["title"][:12], *params)]}
        section.update(extras.get(bank["title"], {}))
        sections.append(section)
    if cls == "OriginalSimpler":
        sections.append(SIMPLER_SLICE)
    return sections


def main_section(banks):
    main = next((b for b in banks if b["title"] == "Main"), None)
    if main is None:
        return None
    params = [p if isinstance(p, str) and not p.startswith("<") else None for p in main["params"]]
    return {"id": "main", "title": "Main", "group": "Main", "pages": [page("Main", *params)]} if any(params) else None


def build():
    live = json.loads(SOURCE.read_text())
    devices = {}
    for cls in TITLES:
        info = live["devices"][cls]
        banks = info["banks"]
        hand = {"InstrumentVector": WAVETABLE, "Drift": DRIFT, "InstrumentMeld": MELD}.get(cls)
        if hand is not None:
            sections = list(hand["sections"])
            main = main_section(banks)
            # The Sound Knobs and the first page use Ableton's own Main bank.
            if main is not None:
                sections.insert(0, main)
            layout = {"title": TITLES[cls], "sections": sections, "mod": hand.get("mod"),
                      "keep": COMMON_KEEP + hand.get("keep", []), "ignore": []}
        else:
            layout = {"title": TITLES[cls], "sections": from_banks(cls, banks), "mod": None,
                      "keep": COMMON_KEEP + [r"Type$", r"Wave$", r"Mode$", r"Algorithm"],
                      "ignore": [n for n in info["names"] if n.endswith("(Legacy)")]}
        devices[cls] = layout
    return {"liveVersion": live["liveVersion"], "order": list(TITLES), "devices": devices}


def check(layouts):
    """Every name a layout uses is one Live has (Meld's names are matched at runtime)."""
    live = json.loads(SOURCE.read_text())["devices"]
    problems = []
    for cls, layout in layouts["devices"].items():
        names = set(live[cls]["names"])
        if cls == "InstrumentMeld":
            continue
        for section in layout["sections"]:
            used = [p for pg in section.get("pages", []) for p in pg["params"] if p]
            used += [m["param"] for m in section.get("menu", []) if m.get("param")]
            used += list(section.get("drawing", {}).get("params", {}).values()) + section.get("drawing", {}).get("bars", [])
            problems += ["%s/%s: %s" % (cls, section["id"], n) for n in used if n not in names]
    return problems


def main():
    layouts = build()
    problems = check(layouts)
    if "--check" in sys.argv:
        if not TARGET.is_file() or json.loads(TARGET.read_text()) != layouts:
            problems.append("Generated layouts are stale. Run scripts/build-native-layouts.py.")
        print("\n".join(problems) or "All names are Live's.")
        sys.exit(1 if problems else 0)
    TARGET.write_text(json.dumps(layouts, indent=1, ensure_ascii=False) + "\n")
    print("Wrote %s (%d synths)" % (TARGET, len(layouts["devices"])))
    if problems:
        print("Names Live doesn't list (left out by the host at bind time):\n  " + "\n  ".join(problems))


if __name__ == "__main__":
    main()
