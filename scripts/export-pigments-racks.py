#!/usr/bin/env python3
"""Generate pre-mapped Ableton Live .adg Instrument Racks from Arturia Pigments NKS presets."""
import argparse
import gzip
import json
from pathlib import Path
import re
import struct
import xml.etree.ElementTree as ET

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


def unpack_msgpack(buf, pos=0):
    b = buf[pos]
    pos += 1
    if b <= 0x7F:
        return b, pos
    if b >= 0xE0:
        return b - 256, pos
    if 0x80 <= b <= 0x8F:
        n = b & 0xF
        out = {}
        for _ in range(n):
            k, pos = unpack_msgpack(buf, pos)
            v, pos = unpack_msgpack(buf, pos)
            out[k] = v
        return out, pos
    if 0x90 <= b <= 0x9F:
        n = b & 0xF
        out = []
        for _ in range(n):
            v, pos = unpack_msgpack(buf, pos)
            out.append(v)
        return out, pos
    if 0xA0 <= b <= 0xBF:
        n = b & 0x1F
        return buf[pos:pos + n].decode("utf-8", "replace"), pos + n
    if b == 0xC0:
        return None, pos
    if b == 0xC2:
        return False, pos
    if b == 0xC3:
        return True, pos
    if b == 0xCC:
        return buf[pos], pos + 1
    if b == 0xCD:
        return struct.unpack(">H", buf[pos:pos + 2])[0], pos + 2
    if b == 0xCE:
        return struct.unpack(">I", buf[pos:pos + 4])[0], pos + 4
    if b == 0xD9:
        n = buf[pos]
        return buf[pos + 1:pos + 1 + n].decode("utf-8", "replace"), pos + 1 + n
    if b == 0xDA:
        n = struct.unpack(">H", buf[pos:pos + 2])[0]
        return buf[pos + 2:pos + 2 + n].decode("utf-8", "replace"), pos + 2 + n
    if b == 0xDC:
        n = struct.unpack(">H", buf[pos:pos + 2])[0]
        pos += 2
        out = []
        for _ in range(n):
            v, pos = unpack_msgpack(buf, pos)
            out.append(v)
        return out, pos
    if b == 0xDE:
        n = struct.unpack(">H", buf[pos:pos + 2])[0]
        pos += 2
        out = {}
        for _ in range(n):
            k, pos = unpack_msgpack(buf, pos)
            v, pos = unpack_msgpack(buf, pos)
            out[k] = v
        return out, pos
    raise ValueError("Unsupported msgpack byte 0x%02x" % b)


def parse_nksf(path):
    data = Path(path).read_bytes()
    if data[:4] != b"RIFF" or data[8:12] != b"NIKS":
        raise ValueError("Not an NKSF file")
    nisi, archive = {}, None
    pos = 12
    while pos + 8 <= len(data):
        cid = data[pos:pos + 4]
        sz = struct.unpack("<I", data[pos + 4:pos + 8])[0]
        payload = data[pos + 8:pos + 8 + sz]
        if cid == b"NISI" and len(payload) > 4:
            nisi, _ = unpack_msgpack(payload, 4)
        elif cid == b"PCHK":
            idx = payload.find(b"22 serialization::archive")
            if idx >= 0:
                archive = payload[idx:]
        pos += 8 + sz + (sz & 1)
    if archive is None:
        raise ValueError("No Pigments archive in NKSF")
    macros = []
    macro_values = []
    for m in range(1, 5):
        match = re.search(rb"Macro%d_Name\s+\d+\s+([^\x00\r\n]{1,24})" % m, archive)
        label = match.group(1).decode("utf-8", "ignore").strip() if match else ""
        macros.append(label or ("Macro %d" % m))
        vmatch = re.search(rb"\bMacro%d\s+([0-9.eE+-]+)" % m, archive)
        try:
            norm = max(0.0, min(1.0, float(vmatch.group(1)))) if vmatch else 0.0
        except ValueError:
            norm = 0.0
        macro_values.append(round(norm * 127.0, 4))
    return nisi, archive, macros, macro_values


def build_template_xml(template_adg):
    with gzip.open(template_adg, "rb") as f:
        xml_bytes = f.read()
    root = ET.fromstring(xml_bytes)

    # 1. Remove any stray Macro/MIDI mapping (<KeyMidi>) on the Chain Mixer Volume and force 0.0 dB unity gain!
    for mp in root.iter("MixerPreset"):
        for vol in mp.iter("Volume"):
            for km in list(vol.findall("KeyMidi")):
                vol.remove(km)
            manual = vol.find("Manual")
            if manual is not None:
                manual.set("Value", "1")

    # 2. Hide Rack Macros and show the Pigments VST3 device directly in the chain!
    #    Unmap ALL 61 VST3 parameters from Rack Macros (MacroControlIndex = -1) so Pigments owns its own
    #    Macros 1-4 bi-directionally even when browsing presets manually inside Pigments' GUI.
    mac_vis = next(root.iter("AreMacroControlsVisible"), None)
    if mac_vis is not None:
        mac_vis.set("Value", "false")
    dev_vis = next(root.iter("AreDevicesVisible"), None)
    if dev_vis is not None:
        dev_vis.set("Value", "true")
    for i in range(16):
        mc = next(root.iter("MacroControls.%d" % i), None)
        if mc is not None:
            man = mc.find("Manual")
            if man is not None:
                man.set("Value", "0")

    # Store all 61 NKS + special-filter parameters directly inside Vst3Preset/ParameterSettings with
    # StoredAllParameters=true and MacroControlIndex=-1 so Live restores all 61 configured sliders
    # directly on Pigments even when loading an .adg preset (where Live does not apply Default.appc).
    sap = next(root.iter("StoredAllParameters"), None)
    if sap is not None:
        sap.set("Value", "true")
    ps = next(root.iter("ParameterSettings"))
    for el in list(ps):
        ps.remove(el)
    for idx, (_, pid) in enumerate(PIGMENTS_NKS_PARAMS):
        item = ET.SubElement(ps, "PluginParameterSettings", {"Id": str(idx)})
        ET.SubElement(item, "Index", {"Value": str(idx)})
        ET.SubElement(item, "VisualIndex", {"Value": str(idx)})
        ET.SubElement(item, "ParameterId", {"Value": str(pid)})
        ET.SubElement(item, "Type", {"Value": "PluginFloatParameter"})
        ET.SubElement(item, "MacroControlIndex", {"Value": "-1"})
        mcr_wrap = ET.SubElement(item, "MidiControllerRange")
        mcr = ET.SubElement(mcr_wrap, "MidiControllerRange", {"Id": "0"})
        ET.SubElement(mcr, "Min", {"Value": "0"})
        ET.SubElement(mcr, "Max", {"Value": "1"})
        ET.SubElement(item, "LomId", {"Value": "0"})
    return ET.tostring(root, encoding="utf-8", xml_declaration=True)


def safe_name(text):
    cleaned = re.sub(r'[/:*?"<>|\\]+', "-", str(text or "").strip())
    return cleaned[:80] or "Preset"


def export_one(nksf_path, template_root_bytes, output_path):
    nisi, archive, macros, _ = parse_nksf(nksf_path)
    root = ET.fromstring(template_root_bytes)
    hex_state = archive.hex().upper()
    for tag in ("ProcessorState", "ControllerState"):
        el = next(root.iter(tag), None)
        if el is not None:
            el.text = hex_state
    output_path.parent.mkdir(parents=True, exist_ok=True)
    with gzip.open(output_path, "wb", compresslevel=1) as f:
        f.write(ET.tostring(root, encoding="utf-8", xml_declaration=True))
    return nisi, macros


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--nks-dir", type=Path, default=Path("/Library/Arturia/Pigments/Third Party/Native Instruments/presets"))
    parser.add_argument("--template", type=Path, default=Path(__file__).resolve().parents[1] / "dist/MK3 Studio Bench Project/MK3 Pigments.adg")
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

    template_bytes = build_template_xml(args.template)
    out_root = args.library / "Presets/Instruments/MK3Live Pigments"

    if args.single is not None:
        nisi, _, _, _ = parse_nksf(args.single)
        types = nisi.get("types") or ["Unsorted"]
        first_type = types[0][0] if isinstance(types[0], (list, tuple)) else types[0]
        target = out_root / safe_name(first_type) / (safe_name(nisi.get("name") or args.single.stem) + ".adg")
        export_one(args.single, template_bytes, target)
        print(target)
        return

    files = sorted(args.nks_dir.glob("*.nksf"))
    if args.limit > 0:
        files = files[:args.limit]
    exported = 0
    for f in files:
        try:
            nisi, _, _, _ = parse_nksf(f)
            types = nisi.get("types") or ["Unsorted"]
            first_type = types[0][0] if isinstance(types[0], (list, tuple)) else types[0]
            target = out_root / safe_name(first_type) / (safe_name(nisi.get("name") or f.stem) + ".adg")
            if args.force or not target.exists():
                export_one(f, template_bytes, target)
            exported += 1
        except Exception:
            continue
    print("Exported %d Pigments racks to %s" % (exported, out_root))


if __name__ == "__main__":
    main()
