#!/usr/bin/env python3
"""Install, roll back, or remove the local app and its paired Live Remote Script."""
import argparse
from contextlib import ExitStack
import ctypes
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import uuid


def replace_tree(source, target):
    """Stage on the destination volume. The running app retains its original executable."""
    with tempfile.TemporaryDirectory(prefix=".mk3live-stage-", dir=target.parent) as scratch:
        stage = Path(scratch) / "tree"
        if source is None:
            if target.exists():
                target.rename(stage)
            return
        shutil.copytree(source, stage, symlinks=True, ignore=shutil.ignore_patterns("__pycache__", "*.pyc"))
        if target.exists():
            libc = ctypes.CDLL(None, use_errno=True)
            if libc.renamex_np(os.fsencode(stage), os.fsencode(target), 2) != 0:  # RENAME_SWAP on macOS
                error = ctypes.get_errno()
                raise OSError(error, os.strerror(error), target)
        else:
            stage.rename(target)


def save(path, data):
    temp = path.with_suffix(".tmp")
    temp.write_text(json.dumps(data))
    os.replace(temp, path)


def owned(target, key):
    if target.is_symlink() or not target.is_dir():
        return False
    if key == "app":
        with (target / "Contents/Info.plist").open("rb") as stream:
            return plistlib.load(stream).get("CFBundleIdentifier") == "local.maschinelive.host"
    init = target / "__init__.py"
    return init.is_file() and "from .surface import HardwareBench" in init.read_text()


def prune_backups(state, current):
    """Called under the install locks after committing the rollback record."""
    if state.is_symlink() or (state / "transaction.json").exists():
        return
    for folder in state.iterdir():
        if folder == current or not re.fullmatch(r"[0-9a-f]{32}", folder.name):
            continue
        if folder.is_symlink() or not folder.is_dir():
            continue
        try:
            if all(p.name in ("app", "script") and owned(p, p.name) for p in folder.iterdir()):
                shutil.rmtree(folder)
        except (OSError, ValueError, plistlib.InvalidFileException) as error:
            print("Skipped backup", folder, error, file=sys.stderr)


def manage(action, bundle, app_dir, library):
    if not library.is_dir():
        raise ValueError("Select the existing Ableton User Library")
    dest = {"app": app_dir / "MK3Live.app", "script": library / "Remote Scripts/MK3Live"}
    for target in dest.values():
        target.parent.mkdir(parents=True, exist_ok=True)
    state = app_dir / ".mk3live-install"
    state.mkdir(exist_ok=True)
    journal, last = state / "transaction.json", state / "previous.json"
    with ExitStack() as stack:
        # Serialize even when two profiles share an application destination or script directory.
        for parent in sorted(set(t.parent for t in dest.values())):
            fd = os.open(parent, os.O_RDONLY)
            stack.callback(os.close, fd)
            fcntl.flock(fd, fcntl.LOCK_EX)

        def restore(record):
            if record["library"] != str(library):
                raise ValueError("Use the same User Library as the previous install")
            for key, target in dest.items():
                copy = state / record["backup"] / key
                replace_tree(copy if copy.exists() else None, target)

        if journal.exists():
            restore(json.loads(journal.read_text()))
            journal.unlink()
        for key, target in dest.items():
            if (target.exists() or target.is_symlink()) and not owned(target, key):
                raise ValueError("Existing destination belongs to another installation: " + str(target))
        if action == "install":
            script = bundle / "Contents/Resources/Remote Scripts/MK3Live"
            if not owned(bundle, "app") or not owned(script, "script"):
                raise ValueError("Build the matched app and Remote Script first")
            subprocess.run(["codesign", "--verify", "--strict", str(bundle)], check=True)
        if action == "rollback" and not last.exists():
            raise ValueError("No previous installation to restore")
        backup = state / uuid.uuid4().hex
        backup.mkdir()
        for key, target in dest.items():
            if target.exists():
                shutil.copytree(target, backup / key, symlinks=True)
        record = {"library": str(library), "backup": backup.name}
        save(journal, record)
        try:
            if action == "rollback":
                restore(json.loads(last.read_text()))
            else:
                replace_tree(bundle if action == "install" else None, dest["app"])
                replace_tree(script if action == "install" else None, dest["script"])
        except BaseException:
            restore(record)
            journal.unlink()
            raise
        os.replace(journal, last)
        try:
            prune_backups(state, backup)
        except OSError as error:
            print("Could not prune old backups:", error, file=sys.stderr)
        print(action, "completed for", dest["app"], "and", dest["script"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=("install", "rollback", "remove"))
    parser.add_argument("--library", required=True, type=Path)
    parser.add_argument("--app-dir", type=Path, default=Path.home() / "Applications")
    parser.add_argument("--bundle", type=Path, default=Path(__file__).resolve().parents[1] / "dist/MK3Live.app")
    args = parser.parse_args()
    manage(args.action, args.bundle.resolve(), args.app_dir.resolve(), args.library.resolve())
