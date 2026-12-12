"""Curated device parameter banks backed by Ableton Live 12's Push/v3 definitions + Pigments NKS profile."""

PIGMENTS_BANKS = [
    ("Main", (
        "Macro 1", "Macro 2", "Macro 3", "Macro 4",
        "F1 Cutoff", "F1 Resonance", "Env Amp Attack", "Env Amp Release",
    )),
    ("Filters", (
        "F1 Cutoff", "F1 Resonance", "F1 Volume", "F1 Pan",
        "F2 Cutoff", "F2 Resonance", "F2 Volume", "F2 Pan",
    )),
    ("Engines", (
        "Eng1 Volume", "Eng1 Filter Mix", "Eng1 Fine", "Filter Routing",
        "Eng2 Volume", "Eng2 Filter Mix", "Eng2 Fine", "Main Volume",
    )),
    ("Envs", (
        "Env Amp Attack", "Env Amp Decay", "Env Amp Sustain", "Env Amp Release",
        "Env 2 Attack", "Env 2 Decay", "Env 2 Sustain", "Env 2 Release",
    )),
    ("FX A/B", (
        "FX A1 Dry/Wet", "FX A2 Dry/Wet", "FX A3 Dry/Wet", "FX Bus A Vol",
        "FX B1 Dry/Wet", "FX B2 Dry/Wet", "FX B3 Dry/Wet", "FX Bus B Vol",
    )),
    ("Aux/Pitch", (
        "Aux 1 Dry/Wet", "Aux 2 Dry/Wet", "Aux 3 Dry/Wet", "FX Send",
        "Glide", "Bend Up", "Bend Down", "Master Tune",
    )),
    ("F1 Modes", (
        "F1 Level", "F1 FM Amount", "F1 Vactrol Time", "F1 Drive",
        "F1 Comb Freq", "F1 Comb Gain", "F1 Frequency Shift", "F1 Morph",
    )),
    ("F2 / Extra", (
        "F1 Feedback", "F1 Spread", "F2 Level", "F2 FM Amount",
        "F2 Comb Freq", "F2 Comb Gain", "F2 Frequency Shift", "F2 Morph",
    )),
]

PIGMENTS_ALIASES = {
    "macro 1": ("macro 1", "m1", "macro1"),
    "macro 2": ("macro 2", "m2", "macro2"),
    "macro 3": ("macro 3", "m3", "macro3"),
    "macro 4": ("macro 4", "m4", "macro4"),
    "f1 cutoff": ("f1 cutoff", "filter 1 cutoff", "filter1 cutoff", "cutoff 1", "cutoff"),
    "f1 resonance": ("f1 resonance", "filter 1 resonance", "filter1 resonance", "resonance 1", "resonance"),
    "f1 volume": ("f1 volume", "filter 1 volume", "filter1 volume"),
    "f1 pan": ("f1 pan", "filter 1 pan", "filter1 pan"),
    "f2 cutoff": ("f2 cutoff", "filter 2 cutoff", "filter2 cutoff", "cutoff 2"),
    "f2 resonance": ("f2 resonance", "filter 2 resonance", "filter2 resonance", "resonance 2"),
    "f2 volume": ("f2 volume", "filter 2 volume", "filter2 volume"),
    "f2 pan": ("f2 pan", "filter 2 pan", "filter2 pan"),
    "eng1 volume": ("eng1 volume", "engine 1 volume", "engine1 volume", "e1 volume"),
    "eng1 filter mix": ("eng1 filter mix", "engine1 filter mix", "engine 1 filter mix", "e1 filter mix"),
    "eng1 fine": ("eng1 fine", "engine 1 fine", "engine1 fine", "e1 fine", "eng1 fine tune"),
    "eng2 volume": ("eng2 volume", "engine 2 volume", "engine2 volume", "e2 volume"),
    "eng2 filter mix": ("eng2 filter mix", "engine2 filter mix", "engine 2 filter mix", "e2 filter mix"),
    "eng2 fine": ("eng2 fine", "engine 2 fine", "engine2 fine", "e2 fine", "eng2 fine tune"),
    "filter routing": ("filter routing", "routing"),
    "main volume": ("main volume", "master volume", "main output", "output volume"),
    "fx send": ("fx send", "voice send level", "send level", "send"),
    "env amp attack": ("env amp attack", "env vca attack", "vca attack", "amp attack", "attack"),
    "env amp decay": ("env amp decay", "env vca decay", "vca decay", "amp decay", "decay"),
    "env amp sustain": ("env amp sustain", "env vca sustain", "vca sustain", "amp sustain", "sustain"),
    "env amp release": ("env amp release", "env vca release", "vca release", "amp release", "release"),
    "env 2 attack": ("env 2 attack", "env2 attack"),
    "env 2 decay": ("env 2 decay", "env2 decay"),
    "env 2 sustain": ("env 2 sustain", "env2 sustain"),
    "env 2 release": ("env 2 release", "env2 release"),
    "fx a1 dry/wet": ("fx a1 dry/wet", "a1 dry/wet", "fx1 dry/wet"),
    "fx a2 dry/wet": ("fx a2 dry/wet", "a2 dry/wet", "fx2 dry/wet"),
    "fx a3 dry/wet": ("fx a3 dry/wet", "a3 dry/wet", "fx3 dry/wet"),
    "fx bus a vol": ("fx bus a vol", "bus a volume", "fx bus a volume"),
    "fx b1 dry/wet": ("fx b1 dry/wet", "b1 dry/wet", "fx4 dry/wet"),
    "fx b2 dry/wet": ("fx b2 dry/wet", "b2 dry/wet", "fx5 dry/wet"),
    "fx b3 dry/wet": ("fx b3 dry/wet", "b3 dry/wet", "fx6 dry/wet"),
    "fx bus b vol": ("fx bus b vol", "bus b volume", "fx bus b volume"),
    "aux 1 dry/wet": ("aux 1 dry/wet", "fx aux1 dry/wet", "aux1 dry/wet"),
    "aux 2 dry/wet": ("aux 2 dry/wet", "fx aux2 dry/wet", "aux2 dry/wet"),
    "aux 3 dry/wet": ("aux 3 dry/wet", "fx aux3 dry/wet", "aux3 dry/wet"),
    "glide": ("glide", "glide time"),
    "bend up": ("bend up", "pitch bend up"),
    "bend down": ("bend down", "pitch bend down"),
    "master tune": ("master tune", "tune"),
    "f1 level": ("f1 level", "filter 1 level", "lowpassgate level"),
    "f1 fm amount": ("f1 fm amount", "filter 1 fm amount", "f1 fm"),
    "f1 vactrol time": ("f1 vactrol time", "vactrol time"),
    "f1 drive": ("f1 drive", "filter 1 drive"),
    "f1 comb freq": ("f1 comb freq", "filter 1 comb freq"),
    "f1 comb gain": ("f1 comb gain", "filter 1 comb gain"),
    "f1 frequency shift": ("f1 frequency shift", "f1 freq shift", "filter 1 frequency shift"),
    "f1 morph": ("f1 morph", "filter 1 morph", "f1 vowel"),
    "f1 feedback": ("f1 feedback", "filter 1 feedback"),
    "f1 spread": ("f1 spread", "filter 1 spread"),
    "f2 level": ("f2 level", "filter 2 level"),
    "f2 fm amount": ("f2 fm amount", "filter 2 fm amount", "f2 fm"),
    "f2 comb freq": ("f2 comb freq", "filter 2 comb freq"),
    "f2 comb gain": ("f2 comb gain", "filter 2 comb gain"),
    "f2 frequency shift": ("f2 frequency shift", "f2 freq shift", "filter 2 frequency shift"),
    "f2 morph": ("f2 morph", "filter 2 morph", "f2 vowel"),
}

# Deterministic 1-based indices in device.parameters (after [0] = Device On) when configured with our
# 45-parameter MK3Live NKS Pigments layout (in export-pigments-racks.py / Save as Default Configuration).
# Guarantees Macros 1-4 ALWAYS map even when Pigments renames them per-preset (Timbre/Time/Unstable/FX),
# and distinguishes Eng1 Fine (21) vs Eng2 Fine (24) which both report display name "Fine".
PIGMENTS_NKS_SLOT_INDEX = {
    "macro 1": 1,
    "macro 2": 2,
    "macro 3": 3,
    "macro 4": 4,
    "f1 cutoff": 5,
    "f1 resonance": 6,
    "env amp attack": 7,
    "env amp release": 8,
    "fx send": 9,
    "main volume": 10,
    "filter routing": 11,
    "f1 volume": 13,
    "f1 pan": 14,
    "f2 cutoff": 15,
    "f2 resonance": 16,
    "f2 volume": 17,
    "f2 pan": 18,
    "eng1 volume": 19,
    "eng1 filter mix": 20,
    "eng1 fine": 21,
    "eng2 volume": 22,
    "eng2 filter mix": 23,
    "eng2 fine": 24,
    "env amp decay": 25,
    "env amp sustain": 26,
    "env 2 attack": 27,
    "env 2 decay": 28,
    "env 2 sustain": 29,
    "env 2 release": 30,
    "fx a1 dry/wet": 31,
    "fx a2 dry/wet": 32,
    "fx a3 dry/wet": 33,
    "fx bus a vol": 34,
    "fx b1 dry/wet": 35,
    "fx b2 dry/wet": 36,
    "fx b3 dry/wet": 37,
    "fx bus b vol": 38,
    "aux 1 dry/wet": 39,
    "aux 2 dry/wet": 40,
    "aux 3 dry/wet": 41,
    "glide": 42,
    "bend up": 43,
    "bend down": 44,
    "master tune": 45,
    "f1 level": 46,
    "f1 fm amount": 47,
    "f1 vactrol time": 48,
    "f1 drive": 49,
    "f1 comb freq": 50,
    "f1 comb gain": 51,
    "f1 frequency shift": 52,
    "f1 morph": 53,
    "f1 feedback": 54,
    "f1 spread": 55,
    "f2 level": 56,
    "f2 fm amount": 57,
    "f2 comb freq": 58,
    "f2 comb gain": 59,
    "f2 frequency shift": 60,
    "f2 morph": 61,
}

# Compact fallback definitions used when running outside Live (e.g. unit tests) or if Live moves internal modules.
FALLBACK_BANKS = {
    "Drift": [
        ("Main", ("Osc 1 Wave", "Osc 2 Wave", "LP Freq", "LP Reso", "Env 1 Attack", "Env 1 Decay", "Env 1 Sustain", "Env 1 Release")),
        ("Oscillators", ("Osc 1 Shape", "Osc 1 Gain", "Osc 2 Detune", "Osc 2 Gain", "Noise Gain", "Osc Mix", "Pitch Mod Amt", "Glide")),
        ("Filter", ("LP Freq", "LP Reso", "LP Type", "HP Freq", "LP Mod Amt 1", "LP Mod Amt 2", "LP Key", "Drift")),
    ],
    "InstrumentVector": [
        ("Main", ("Osc 1 Pos", "Osc 2 Pos", "Filter 1 Freq", "Filter 1 Res", "Amp Attack", "Amp Decay", "Amp Sustain", "Amp Release")),
        ("Osc 1", ("Osc 1 Pos", "Osc 1 Effect 1", "Osc 1 Effect 2", "Osc 1 Gain", "Osc 1 Semi", "Osc 1 Detune", "Osc 1 Pan", "Sub Gain")),
        ("Filter", ("Filter 1 Freq", "Filter 1 Res", "Filter 1 Drive", "Filter 1 Slope", "Filter 2 Freq", "Filter 2 Res", "Filter 2 Drive", "Filter Routing")),
    ],
    "InstrumentMeld": [
        ("Main", ("A Macro 1", "A Macro 2", "A Filter Freq", "A Filter Res", "A Amp Attack", "A Amp Decay", "A Amp Sustain", "A Amp Release")),
    ],
    "Operator": [
        ("Main", ("Osc-A Level", "Osc-B Level", "Filter Freq", "Filter Res", "A Attack", "A Decay", "A Sustain", "A Release")),
    ],
    "UltraAnalog": [
        ("Main", ("F1 Freq", "F1 Res", "AEG1 Attack", "AEG1 Decay", "AEG1 Sustain", "AEG1 Release", "OSC1 Level", "OSC2 Level")),
    ],
    "AutoFilter": [
        ("Main", ("Frequency", "Resonance", "Filter Type", "Env. Modulation", "LFO Amount", "LFO Frequency", "Drive", "Dry/Wet")),
    ],
    "Eq8": [
        ("Band 1-4", ("1 Frequency A", "1 Gain A", "2 Frequency A", "2 Gain A", "3 Frequency A", "3 Gain A", "4 Frequency A", "4 Gain A")),
        ("Band 5-8", ("5 Frequency A", "5 Gain A", "6 Frequency A", "6 Gain A", "7 Frequency A", "7 Gain A", "8 Frequency A", "8 Gain A")),
    ],
    "Reverb": [
        ("Main", ("Decay Time", "Size", "PreDelay", "Stereo Image", "In Filter Freq", "HiShelf Gain", "Diffuse", "Dry/Wet")),
    ],
    "Delay": [
        ("Main", ("L Time", "R Time", "Feedback", "Filter Freq", "Filter Width", "Mod Freq", "Mod Filter", "Dry/Wet")),
    ],
}

BIPOLAR_KEYWORDS = ("pan", "tune", "detune", "transpose", "fine", "balance", "pitch", "shift", "bend", "gain a", "gain b", "stereo")

_CACHED_DEFINITIONS = None


def _extract_bank_entry(bank_data):
    """Support Push2/v3 dict entries ({'Parameters': (...)}) and legacy plain tuples/lists."""
    if isinstance(bank_data, dict):
        for key in ("Parameters", "parameters"):
            if key in bank_data:
                return tuple(bank_data[key])
        return ()
    if isinstance(bank_data, (list, tuple)):
        return tuple(bank_data)
    return ()


def _shorten_bank_name(title):
    text = str(title or "").strip()
    if text in ("Main", "Best of", "Main Bank"):
        return "Main"
    for prefix in ("Oscillator ", "Envelope ", "Filter "):
        if text.startswith(prefix) and len(text) > 10:
            short = {"Oscillator ": "Osc ", "Envelope ": "Env ", "Filter ": "Filt "}[prefix]
            text = short + text[len(prefix):]
    return text[:14] or "Bank"


def load_live_bank_definitions():
    """Load Ableton Live's built-in Push2 & v3/v2 parameter bank tables when running inside Live."""
    global _CACHED_DEFINITIONS
    if _CACHED_DEFINITIONS is not None:
        return _CACHED_DEFINITIONS
    merged = {}
    for cls, banks in FALLBACK_BANKS.items():
        merged[cls] = list(banks)

    sources = [
        ("ableton.v2.control_surface.default_bank_definitions", "BANK_DEFINITIONS"),
        ("ableton.v3.control_surface.default_bank_definitions", "BANK_DEFINITIONS"),
        ("Push2.custom_bank_definitions", "BANK_DEFINITIONS"),
    ]
    for module_name, attr in sources:
        try:
            mod = __import__(module_name, fromlist=[attr])
            defs = getattr(mod, attr, None)
            if not defs or not hasattr(defs, "items"):
                continue
            for class_name, banks_map in defs.items():
                if not hasattr(banks_map, "items"):
                    continue
                parsed = []
                for bank_name, bank_data in banks_map.items():
                    params = _extract_bank_entry(bank_data)
                    if any(p for p in params):
                        parsed.append((_shorten_bank_name(bank_name), tuple(params[:8])))
                if parsed:
                    merged[str(class_name)] = parsed
        except Exception:
            continue
    _CACHED_DEFINITIONS = merged
    return merged


def is_pigments_device(device):
    if device is None:
        return False
    cls = str(getattr(device, "class_name", "") or "")
    if cls not in ("PluginDevice", "AuPluginDevice", ""):
        return False
    dname = str(getattr(device, "name", "") or "").lower()
    disp = str(getattr(device, "class_display_name", "") or "").lower()
    if "pigments" in dname or "pigments" in disp:
        return True
    if cls in ("PluginDevice", "AuPluginDevice"):
        names = {str(getattr(p, "name", "") or "").lower() for p in (getattr(device, "parameters", ()) or ())}
        if ("f1 cutoff" in names and "f1 resonance" in names) or "fx a1 dry/wet" in names:
            return True
    return False


def is_unconfigured_pigments(device):
    if not is_pigments_device(device):
        return False
    params = list(getattr(device, "parameters", ()) or ())
    return len(params) <= 1


def find_pigments_in_rack(device):
    """If an Instrument Rack wraps a single Pigments plugin chain, return that Pigments device."""
    if device is None or not getattr(device, "can_have_chains", False):
        return None
    chains = list(getattr(device, "chains", ()) or ())
    for chain in chains:
        for child in getattr(chain, "devices", ()) or ():
            if is_pigments_device(child):
                return child
    return None


def _build_param_lookup(device):
    params = list(getattr(device, "parameters", ()) or ())
    by_exact = {}
    by_lower = {}
    for param in params:
        if param is None:
            continue
        pname = str(getattr(param, "name", "") or "")
        orig = str(getattr(param, "original_name", "") or "")
        if pname and pname not in by_exact:
            by_exact[pname] = param
        if orig and orig not in by_exact:
            by_exact[orig] = param
        if pname and pname.lower() not in by_lower:
            by_lower[pname.lower()] = param
        if orig and orig.lower() not in by_lower:
            by_lower[orig.lower()] = param
    return params, by_exact, by_lower


def _has_nks_slot_layout(raw_params):
    """Detect our 45-param (or 8-param) Pigments NKS order where [1..4]=Macros 1-4, [5]=F1 Cutoff, [6]=F1 Reso."""
    if len(raw_params) < 7:
        return False
    p5 = str(getattr(raw_params[5], "name", "") or "").lower()
    p6 = str(getattr(raw_params[6], "name", "") or "").lower()
    return ("cutoff" in p5 and ("f1" in p5 or "filter 1" in p5 or "filter1" in p5)) and (
        "res" in p6 and ("f1" in p6 or "filter 1" in p6 or "filter1" in p6)
    )


def _resolve_pigments_param(target, by_lower, raw_params=None, use_slots=False):
    key = target.lower()
    # When configured in our deterministic NKS layout, prefer slot indices for Macros 1-4 (which Pigments
    # can rename per preset!) and Eng1/Eng2 Fine (which both share display name "Fine").
    if use_slots and raw_params is not None and key in ("macro 1", "macro 2", "macro 3", "macro 4", "eng1 fine", "eng2 fine"):
        slot = PIGMENTS_NKS_SLOT_INDEX.get(key)
        if slot is not None and slot < len(raw_params):
            return raw_params[slot]
    if key in by_lower:
        return by_lower[key]
    aliases = PIGMENTS_ALIASES.get(key, ())
    for alias in aliases:
        if alias in by_lower:
            return by_lower[alias]
    if use_slots and raw_params is not None:
        slot = PIGMENTS_NKS_SLOT_INDEX.get(key)
        if slot is not None and slot < len(raw_params):
            return raw_params[slot]
    # Substring fallback for VST3 names like "Filter 1 Cutoff (Hz)"
    for cand in (key,) + tuple(aliases):
        if len(cand) < 4:
            continue
        for pname, param in by_lower.items():
            if cand in pname:
                return param
    return None


def _resolve_pigments_banks(pigments):
    raw_params, _, by_lower = _build_param_lookup(pigments)
    use_slots = _has_nks_slot_layout(raw_params)
    banks = []
    for bname, names in PIGMENTS_BANKS:
        resolved = [_resolve_pigments_param(n, by_lower, raw_params=raw_params, use_slots=use_slots) for n in names]
        if any(p is not None for p in resolved):
            banks.append((bname, resolved))
    if banks:
        return banks
    usable = raw_params[1:] if len(raw_params) > 1 else []
    return [("Bank %d" % (i // 8 + 1), usable[i:i + 8]) for i in range(0, len(usable), 8)] or [("Main", [])]


def _slot_name(entry):
    if isinstance(entry, str):
        return entry or None
    if entry is None:
        return None
    for attr in ("default_parameter_name", "_default_parameter_name"):
        val = getattr(entry, attr, None)
        if isinstance(val, str) and val:
            return val
    return None


def _resolve_banks(device, definitions):
    """Return list of (bank_name, [param_or_None x <=8]) for `device`."""
    if device is None:
        return []

    # 1. Rack devices: if it wraps Pigments, prefer direct Pigments VST3 parameters whenever
    #    Pigments' Macros 1-4 are unmapped/enabled (making MK3 <-> Pigments 100% bi-directional even
    #    when browsing presets inside Pigments' own GUI!). Fall back to Rack Macros for legacy mapped Racks.
    if getattr(device, "can_have_chains", False):
        pigments = find_pigments_in_rack(device)
        if pigments is not None:
            direct_banks = _resolve_pigments_banks(pigments)
            direct_macros = direct_banks[0][1][:4] if direct_banks else []
            direct_macros_enabled = any(p is not None and getattr(p, "is_enabled", True) for p in direct_macros)
            visible_macros = int(getattr(device, "visible_macro_count", 0) or 0)
            if direct_macros_enabled or visible_macros == 0:
                return direct_banks
            # Legacy Rack with Rack Macros 1-4 mapped to Pigments Macros 1-4
            all_params = list(getattr(device, "parameters", ()) or ())[1:]
            macros = all_params[:visible_macros]
            if visible_macros <= 4:
                direct_tail = direct_banks[0][1][4:] if direct_banks else []
                first_bank = list(macros[:4]) + [None] * max(0, 4 - len(macros[:4])) + list(direct_tail)
                return [("Main", first_bank)] + direct_banks[1:]
            banks = []
            for start in range(0, len(macros), 8):
                chunk = macros[start:start + 8]
                label = "Macros" if start == 0 else "Macros %d" % (start // 8 + 1)
                banks.append((label, chunk))
            return banks + direct_banks[1:]
        if getattr(device, "visible_macro_count", 0):
            all_params = list(getattr(device, "parameters", ()) or ())[1:]
            macro_count = int(getattr(device, "visible_macro_count", 0))
            macros = all_params[:macro_count]
            banks = []
            for start in range(0, len(macros), 8):
                chunk = macros[start:start + 8]
                label = "Macros" if start == 0 else "Macros %d" % (start // 8 + 1)
                banks.append((label, chunk))
            return banks

    # 2. Direct Pigments VST3/AU plugin device
    if is_pigments_device(device):
        return _resolve_pigments_banks(device)

    # 3. Native Ableton Live devices via Push2 / v3 / v2 BANK_DEFINITIONS
    class_name = str(getattr(device, "class_name", "") or "")
    if class_name and class_name in definitions:
        _, by_exact, by_lower = _build_param_lookup(device)
        banks = []
        for bname, names in definitions[class_name]:
            resolved = []
            for entry in names:
                pname = _slot_name(entry)
                if not pname:
                    resolved.append(None)
                else:
                    p = by_exact.get(pname) or by_lower.get(pname.lower())
                    resolved.append(p)
            if any(p is not None for p in resolved):
                banks.append((bname, resolved))
        if banks:
            return banks

    # 4. Generic fallback: slice device.parameters[1:] into banks of 8
    raw = list(getattr(device, "parameters", ()) or ())[1:]
    if not raw:
        return []
    return [("Bank %d" % (i // 8 + 1), raw[i:i + 8]) for i in range(0, len(raw), 8)]


# Keep the eight physical controls in a predictable order across bank-definition
# changes. Only expose a shortcut bank if Live resolves enough of its parameters.
EFFECT_CONTROLS = {
    "Eq8": [
        ("Band %d" % i, tuple("%d %s A" % (i, key) for key in ("Filter On", "Filter Type", "Frequency", "Gain", "Resonance"))
         + ("Scale", "Adaptive Q", "Output Gain"))
        for i in range(1, 9)
    ],
    "AutoFilter": [("Filter", ("Frequency", "Resonance", "Filter Type", "Drive", "Env. Modulation",
                               "LFO Amount", "LFO Frequency", "Dry/Wet"))],
    "Compressor2": [("Dynamics", ("Threshold", "Ratio", "Attack", "Release", "Knee", "Model",
                                   "Output Gain", "Dry/Wet"))],
    "Delay": [("Repeats", ("L Time", "R Time", "Feedback", "Freeze", "Filter Freq", "Filter Width",
                           "Mod Freq", "Dry/Wet"))],
    "Echo": [("Echo", ("L Time", "R Time", "Feedback", "Input Gain", "Reverb", "Stereo Width",
                       "Output Gain", "Dry/Wet"))],
    "Reverb": [("Space", ("PreDelay", "Size", "Decay Time", "Stereo Image", "In Filter Freq",
                          "HiShelf Gain", "Diffuse", "Dry/Wet"))],
    "Roar": [("Drive", ("Drive", "Tone", "Amount", "Bias", "Feedback", "Compress", "Output Gain", "Dry/Wet"))],
}
EFFECT_CONTROLS["Delay2"] = EFFECT_CONTROLS["Delay"]
EFFECT_CONTROLS["AutoFilter2"] = EFFECT_CONTROLS["AutoFilter"]


def device_banks(device):
    banks = _resolve_banks(device, load_live_bank_definitions())
    layouts = EFFECT_CONTROLS.get(getattr(device, "class_name", ""))
    if not layouts:
        return banks
    _, _, lookup = _build_param_lookup(device)
    shortcuts = []
    for title, names in layouts:
        params = [lookup.get(n.lower()) for n in names]
        if sum(p is not None for p in params) >= 4 and not any(params == old for _, old in banks):
            shortcuts.append((title, params))
    return shortcuts + banks


def param_norm(param):
    if param is None:
        return 0.0
    lo = float(getattr(param, "min", 0.0))
    hi = float(getattr(param, "max", 1.0))
    val = float(getattr(param, "value", lo))
    if hi <= lo:
        return 0.0
    return max(0.0, min(1.0, (val - lo) / (hi - lo)))


def param_bipolar(param):
    if param is None:
        return False
    lo = float(getattr(param, "min", 0.0))
    hi = float(getattr(param, "max", 1.0))
    if lo < 0.0 < hi:
        return True
    pname = str(getattr(param, "name", "") or "").lower()
    return any(word in pname for word in BIPOLAR_KEYWORDS)
