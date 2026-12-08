#!/usr/bin/env python3
"""Generate pre-mapped Ableton Live .adg Instrument Racks from Arturia Pigments NKS presets."""
import argparse
import json
from pathlib import Path
import subprocess

# All 61 Arturia Pigments 7 NKS VST3 parameters (exact display_name + VST3 ParamID).
# Written into Ableton Live 12's native Plug-In Default Configuration (Default.appc) so EVERY
# Pigments VST3 instance — whether dropped from Ableton's Plug-Ins browser, browsed manually inside
# Pigments' GUI, or loaded via MK3Live's Pigments Browser — exposes all 61 parameters bi-directionally.
PIGMENTS_NKS_PARAMS = [
    ("Macro 1", 1),
    ("Macro 2", 2),
    ("Macro 3", 3),
    ("Macro 4", 4),
    ("F1 Cutoff", 165),
    ("F1 Resonance", 166),
    ("Env VCA Attack", 5),
    ("Env VCA Release", 8),
    ("Voice Send Level", 203),
    ("Master Volume", 0),
    ("Filter Routing", 200),
    ("Voice Pan", 202),
    ("F1 Volume", 180),
    ("F1 Pan", 181),
    ("F2 Cutoff", 183),
    ("F2 Resonance", 184),
    ("F2 Volume", 198),
    ("F2 Pan", 199),
    ("Engine 1 Volume", 160),
    ("Engine1 Filter Mix", 161),
    ("Fine", 1181),
    ("Engine 2 Volume", 162),
    ("Engine2 Filter Mix", 163),
    ("Fine", 1233),
    ("Env VCA Decay", 6),
    ("Env VCA Sustain", 7),
    ("Env 2 Attack", 13),
    ("Env 2 Decay", 14),
    ("Env 2 Sustain", 15),
    ("Env 2 Release", 16),
    ("FX A1 Dry/Wet", 205),
    ("FX A2 Dry/Wet", 283),
    ("FX A3 Dry/Wet", 361),
    ("Bus A Volume", 906),
    ("FX B1 Dry/Wet", 439),
    ("FX B2 Dry/Wet", 517),
    ("FX B3 Dry/Wet", 595),
    ("Bus B Volume", 907),
    ("FX AUX1 Dry/Wet", 673),
    ("FX AUX2 Dry/Wet", 751),
    ("FX AUX3 Dry/Wet", 829),
    ("Glide", 914),
    ("Bend Up", 916),
    ("Bend Down", 917),
    ("Master Tune", 918),
    # Bank 7: Filter 1 Special Modes (LPG, FM, Drive, Comb, Formant)
    ("F1 Level", 1074),
    ("F1 FM Amount", 179),
    ("F1 Vactrol Time", 1076),
    ("F1 Drive", 168),
    ("F1 Comb Freq", 171),
    ("F1 Comb Gain", 172),
    ("F1 Frequency Shift", 175),
    ("F1 Morph", 176),
    # Bank 8: F1 Phaser/Surgeon + Filter 2 Special Modes
    ("F1 Feedback", 174),
    ("F1 Spread", 169),
    ("F2 Level", 1077),
    ("F2 FM Amount", 197),
    ("F2 Comb Freq", 189),
    ("F2 Comb Gain", 190),
    ("F2 Frequency Shift", 193),
    ("F2 Morph", 194),
]

PIGMENTS_VST3_DEVICE_ID = "device:vst3:instr:41727475-4156-4953-4b61-743150726f63?n=Pigments"


def build_pigments_default_appc():
    """Return Ableton Live 12 Default.appc JSON dict for Arturia Pigments VST3 with all 61 NKS parameters."""
    params = []
    for i, (name, pid) in enumerate(PIGMENTS_NKS_PARAMS):
        params.append({
            "name": name,
            "id": pid,
            "x-slot": i // 4,
            "y-slot": i % 4,
        })
    return {
        "id": "application/vnd.ableton.plugin-configuration",
        "version": "1.0",
        "device-id": PIGMENTS_VST3_DEVICE_ID,
        "mpe-enabled": True,
        "mpe-settings": {
            "zone-type": 0,
            "first-note-channel": 1,
            "last-note-channel": 15,
        },
        "groups": [
            {
                "name": "Default",
                "parameters": params,
            }
        ],
    }


def write_pigments_default_appc(library_root):
    dest = Path(library_root) / "Defaults/Plug-In Configurations/VST3s/Arturia/Pigments/Default.appc"
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text(json.dumps(build_pigments_default_appc(), indent=4) + "\n", encoding="utf-8")
    return dest


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--nks-dir", type=Path, default=Path("/Library/Arturia/Pigments/Third Party/Native Instruments/presets"))
    parser.add_argument("--template", type=Path, default=None)
    parser.add_argument("--library", type=Path, default=Path.home() / "Music/Ableton/User Library")
    parser.add_argument("--limit", type=int, default=0, help="Export at most N presets (0 = all)")
    parser.add_argument("--single", type=Path, default=None, help="Export a single .nksf file")
    parser.add_argument("--force", action="store_true", help="Overwrite existing exported .adg files")
    parser.add_argument("--default-config-only", action="store_true", help="Only write Pigments Default.appc")
    args = parser.parse_args()

    appc_path = write_pigments_default_appc(args.library)
    print("Wrote %d-parameter Pigments default configuration to %s" % (len(PIGMENTS_NKS_PARAMS), appc_path))
    if args.default_config_only:
        return

    here = Path(__file__).resolve().parent
    bundled = here.parent / "MacOS" / "MK3LiveHost"
    cmd = [str(bundled)] if bundled.is_file() else ["swift", "run", "--package-path", str(here.parent), "-c", "release", "MK3LiveHost"]
    cmd += ["--pigments-tool"]
    if args.single:
        cmd += ["adg", "--nksf", str(args.single)]
    else:
        cmd += ["export", "--nks-dir", str(args.nks_dir), "--limit", str(args.limit)]
        if args.force:
            cmd.append("--force")
    cmd += ["--library", str(args.library)]
    if args.template:
        cmd += ["--template", str(args.template)]
    subprocess.run(cmd, check=True)


if __name__ == "__main__":
    main()
