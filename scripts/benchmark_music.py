"""Silent pad and live workload trials, and physical strike / line-output recordings."""
from array import array
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time
import wave

ROOT = Path(__file__).resolve().parents[1]
MUSIC_MODES = ("pads", "workload", "instruments", "pigments")


def physical_onsets(path, hits, levels):
    """Find the first threshold crossing per channel, using the same recording clock."""
    edges = [[], []]
    clipped = [0, 0]
    with wave.open(str(path), "rb") as stream:
        rate = stream.getframerate()
        width = stream.getsampwidth()
        if stream.getnchannels() != 2 or width not in (2, 3, 4) or rate < 44100:
            raise ValueError("Expected stereo 16/24/32-bit PCM WAV at 44.1 kHz or higher")
        full = 1 << (8 * width - 1)
        thresholds = [full * 10 ** (db / 20) for db in levels]
        frame = 0
        last = [-rate, -rate]
        while True:
            data = stream.readframes(16384)
            if not data:
                break
            if len(data) % (2 * width):
                raise ValueError("Truncated WAV frame")
            if width == 3:
                values = [int.from_bytes(data[i:i+3], "little", signed=True) for i in range(0, len(data), 3)]
            else:
                values = array("h" if width == 2 else "i", data)
                if sys.byteorder != "little":
                    values.byteswap()
            for i, value in enumerate(values):
                ch = i % 2
                if abs(value) >= full - 1:
                    clipped[ch] += 1
                if abs(value) < thresholds[ch]:
                    continue
                pos = frame + i // 2
                if pos < rate // 4:
                    raise ValueError("Leave 250 ms of silence first or raise the onset thresholds")
                if pos - last[ch] >= rate // 10:
                    edges[ch].append(pos)
                last[ch] = pos
            frame += len(values) // 2
        if frame != stream.getnframes():
            raise ValueError("Truncated recording")
    taps, sounds = edges
    pairs, j, extras = [], 0, 0
    for i, tap in enumerate(taps):
        while j < len(sounds) and sounds[j] < tap:
            extras += 1
            j += 1
        limit = min(tap + rate // 5, taps[i+1] if i+1 < len(taps) else frame)
        if j < len(sounds) and sounds[j] < limit:
            pairs.append((tap, sounds[j]))
            j += 1
    delays = [round((end-start) * 1e9 / rate) for start, end in pairs]
    issues = dict(strike_count_error=abs(hits-len(taps)), missing_audio=len(taps)-len(pairs),
                  extra_audio=extras+len(sounds)-j, clipped=sum(clipped),
                  simultaneous_edges=delays.count(0),
                  close_taps=sum(b-a < rate // 4 for a, b in zip(taps, taps[1:])))
    return delays, dict(rate=rate, tap_frames=taps, audio_frames=sounds, pairs=pairs), issues


def check_fixture():
    """Only allow the locally generated silent file, unchanged since generation."""
    import gzip
    import runpy
    versions = Path.home() / "Library/Preferences/Ableton"
    log = max(versions.glob("Live */Log.txt"), key=lambda f: f.stat().st_mtime)
    with log.open(errors="replace") as f:
        path = None
        for line in f:
            if 'Loading document "' in line:
                path = Path(line.split('Loading document "', 1)[1].split('"')[0])
    if not path or path.name != "MK3 Load.als":
        raise SystemExit("Open the generated MK3 Load.als in Live first.")
    fixture = runpy.run_path(str(ROOT / "scripts/build-fixtures.py"))
    with tempfile.TemporaryDirectory() as folder:
        fixture["build_workload"](fixture["CORE"], Path(folder))
        with gzip.open(path) as active, gzip.open(Path(folder) / path.name) as generated:
            if active.read() != generated.read():
                raise SystemExit("Fixture differs. Generate a fresh MK3 Load.als.")
    return log


def music_samples(mode, count):
    """Build before interrupting the app. The test bridge and installed app cannot own the same port."""
    live = mode != "pads"
    if live:
        check_fixture()
    test = ["swift", "test", "--scratch-path", ".build/music", "-c", "release"]
    subprocess.run(test + ["list"], cwd=ROOT, check=True, stdout=subprocess.DEVNULL)
    if live:
        check_fixture()
    with tempfile.TemporaryDirectory() as folder:
        output = Path(folder) / "music.json"
        env = dict(os.environ, MK3_MUSIC=mode, MK3_MUSIC_COUNT=str(count), MK3_MUSIC_OUTPUT=str(output))
        running = live and subprocess.run(["pgrep", "-x", "MK3LiveHost"], stdout=subprocess.DEVNULL).returncode == 0
        if running:
            subprocess.run(["osascript", "-e", 'tell application id "local.maschinelive.host" to quit'], check=True)
        try:
            if running:
                for _ in range(60):
                    if subprocess.run(["pgrep", "-x", "MK3LiveHost"], stdout=subprocess.DEVNULL).returncode:
                        break
                    time.sleep(.1)
                else:
                    raise SystemExit("MK3Live is still running")
            subprocess.run(test + ["--skip-build", "--filter", "MusicBenchmarks"],
                           env=env, cwd=ROOT, check=True)
            results = json.loads(output.read_text())
        finally:
            if running:
                subprocess.run(["open", str(Path.home() / "Applications/MK3Live.app")], check=True)
    return results
