#!/usr/bin/env python3
"""Find candidate API names in bundled controller scripts without executing them.

Use only with a trusted Live installation. A name reference does not establish
the receiver, signature or runtime availability. Missing names prove nothing.
"""
import argparse
import json
from pathlib import Path
import plistlib
import runpy

FOLDERS = ("ableton", "_Framework", "Push", "Push2", "pushbase")
DEFAULT = """delete_track delete_return_track duplicate_track move_track reorder_track
move_device show_view hide_view focus_view scroll_view is_view_visible
preview_item load_item hotswap_target search_query split_clip duplicate_time""".split()


def references(code, names):
    for name in sorted(names.intersection(code.names)):
        yield name, code.qualname
    for child in code.consts:
        if isinstance(child, type(code)):
            yield from references(child, names)


def audit(app, names):
    contents = app / "Contents"
    version = plistlib.loads((contents / "Info.plist").read_bytes())["CFBundleShortVersionString"]
    root = contents / "App-Resources" / "MIDI Remote Scripts"
    reader = runpy.run_path(str(Path(__file__).with_name("extract-live-device-params.py")))["Reader"]
    hits = {name: [] for name in names}
    count = 0
    for folder in FOLDERS:
        paths = sorted(p for p in (root / folder).rglob("*.pyc") if "__pycache__" not in p.parts)
        if not paths:
            raise SystemExit("Missing scripts in %s" % (root / folder))
        for path in paths:
            data = path.read_bytes()
            if data[:4] != b"\xa7\r\r\n":
                raise SystemExit("Expected CPython 3.11 bytecode in %s" % path)
            code = reader(data[16:]).obj()
            for name, owner in references(code, names):
                hits[name].append("%s:%s" % (path.relative_to(root), owner))
            count += 1
    return dict(build=version, files=count, folders=FOLDERS, name_references=hits)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=Path("/Applications/Ableton Live 12 Suite.app"))
    parser.add_argument("names", nargs="*", default=DEFAULT)
    args = parser.parse_args()
    print(json.dumps(audit(args.app, set(args.names)), indent=2, sort_keys=True))
