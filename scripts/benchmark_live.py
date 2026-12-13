"""Opt-in installed host + Live trial. The generated MK3 Probe Set must be open."""
from collections import defaultdict
import csv
import json
import os
from pathlib import Path
import subprocess
import tempfile
import time


def resource_samples(live, host, deadline, output=None):
    with tempfile.TemporaryFile(mode="w+") as log:
        monitor = subprocess.Popen(["top", "-l", "0", "-s", "1", "-pid", live, "-pid", host,
                                    "-stats", "pid,command,cpu,mem,threads,idleW,power"], stdout=log)
        try:
            while time.monotonic() < deadline:
                if output and output.exists():
                    break
                if monitor.poll() is not None:
                    raise SystemExit("Process monitor stopped unexpectedly.")
                if output:
                    try:
                        os.kill(int(host), 0)
                    except ProcessLookupError:
                        raise SystemExit("MK3Live exited before publishing the trial.")
                time.sleep(.25)
            else:
                if output:
                    raise SystemExit("Live trial timed out.")
        finally:
            monitor.terminate()
            monitor.wait()
        log.seek(0)
        resources = defaultdict(list)
        for line in log:
            parts = line.split()
            if len(parts) == 7 and parts[0] in (host, live):
                resources[parts[1]].append([p.rstrip("+-") for p in parts[2:]])
    return dict(resources)


def passive_profile(seconds):
    pids = [subprocess.check_output(["pgrep", "-x", name], text=True).strip()
            for name in ("Live", "MK3LiveHost")]
    if not all(pid.isdigit() for pid in pids):
        raise SystemExit("Expected one running instance each of MK3Live and Live.")
    return resource_samples(*pids, time.monotonic() + seconds)


def live_trial(count, window, hardware=False, listener=False):
    app = Path.home() / "Applications/MK3Live.app"
    live = subprocess.check_output(["pgrep", "-x", "Live"], text=True).strip()
    if not live.isdigit() or not app.exists():
        raise SystemExit("Expected one running Ableton Live and the installed MK3Live.app.")
    with tempfile.TemporaryDirectory() as folder:
        output = Path(folder) / "trial.json"
        if subprocess.run(["pgrep", "-x", "MK3LiveHost"], stdout=subprocess.DEVNULL).returncode == 0:
            subprocess.run(["osascript", "-e", 'tell application id "local.maschinelive.host" to quit'], check=True)
        for _ in range(50):
            if subprocess.run(["pgrep", "-x", "MK3LiveHost"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode:
                break
            time.sleep(.1)
        else:
            raise SystemExit("MK3Live did not quit. No trial started.")
        target = "hardware" if hardware else "software"
        subprocess.run(["open", str(app), "--args", "--measure-live", str(output), str(count), window,
                        target + ("-listener" if listener else "")], check=True)
        launch_deadline = time.monotonic() + 10
        while True:
            host = subprocess.run(["pgrep", "-x", "MK3LiveHost"], capture_output=True, text=True).stdout.strip()
            if host.isdigit():
                break
            if time.monotonic() >= launch_deadline:
                raise SystemExit("Expected one MK3Live process after launch.")
            time.sleep(.1)
        deadline = time.monotonic() + 20 + count * .25
        resources = resource_samples(live, host, deadline, output)
        data = json.loads(output.read_text())
        data["resources"] = resources
        return data


def live_samples(data):
    samples = defaultdict(list)
    # Intersect causal bounds across the run. One startup ping can be badly
    # asymmetric when Live is opening the Set. Never report a negative duration.
    lower = max((r["sentNs"] - r["arrivedNs"] for r in data["rows"]), default=0)
    upper = min((min(r["state"] - r["published"], r.get("returnedNs", r["state"]) - r["finishNs"])
                 for r in data["rows"]), default=0)
    data["offset_bounds_ns"] = [lower, upper]
    offset = (lower + upper) // 2
    rows = data["rows"]
    if not rows:
        raise ValueError("Incomplete trial")
    for row in rows:
        def interval(name, start, end, adjust=0):
            if name.endswith(".est") and lower > upper:
                return
            if start in row and end in row:
                duration = row[end] - row[start] + adjust
                if duration >= 0:
                    samples[name].append(duration)
        interval("input.send", "input", "sentNs")
        interval("send.read.est", "sentNs", "arrivedNs", offset)
        interval("live.queue", "arrivedNs", "applyNs")
        interval("live.apply", "applyNs", "finishNs")
        interval("input.liveFinish.est", "input", "finishNs", offset)
        interval("selection.publish", "selectionNs", "published")
        interval("selection.state.est", "selectionNs", "state", -offset)
        interval("finish.publish", "finishNs", "published")
        interval("publish.state.est", "published", "state", -offset)
        interval("input.state", "input", "state")
        other = row["state"] - row["sentNs"] - (row["published"] - row["arrivedNs"])
        if other >= 0:
            samples["bridge.outAndBack"].append(other)
        for end in ("ledGenerated", "ledWritten", "rendered", "usb0", "usb1"):
            interval("state." + end, "state", end)
            if end in ("ledWritten", "usb0", "usb1"):
                interval("input." + end, "input", end)
                interval("selection." + end + ".est", "selectionNs", end, -offset)
    return dict(samples)


def pad_samples(files, modes=None):
    samples = defaultdict(list)
    unmatched = 0
    for path in files:
        pending = {}
        velocity = "unknown"
        with path.open() as stream:
            previous = 0
            for row in csv.DictReader(stream, delimiter="\t"):
                t, i, flags = (int(row[k]) for k in ("uptime_ns", "index", "span"))
                if t < previous:
                    raise ValueError("Capture timestamps out of order")
                previous = t
                if row["kind"] == "velocityMode":
                    velocity = {0: "fixed", 1: "firstContact", 2: "peak2ms", 3: "peak4ms", 4: "peak8ms", 5: "16velocities"}.get(int(row["value"]), "unknown")
                if row["kind"] == "pad" and flags in (1, 2, 3):
                    # Pressure release can precede the explicit off flag. Do not
                    # pair a leftover edge with a later strike on the same pad.
                    if i in pending:
                        unmatched += 1
                    pending[i] = (flags == 1, t, velocity)
                elif row["kind"] == "padMidiSent" and flags & 0xf0 in (0x80, 0x90):
                    on = flags & 0xf0 == 0x90
                    if on and i in pending and not pending[i][0]:
                        pending.pop(i)
                        unmatched += 1
                    if i in pending and pending[i][0] == on:
                        _, start, mode = pending.pop(i)
                        if modes is not None and on:
                            modes.add(mode)
                        samples["pad.on" if on else "pad.off"].append(t - start)
        unmatched += len(pending)
    return dict(samples), unmatched
