"""Repeatable MK3Live performance tests. Default runs use software fixtures only."""
from pathlib import Path
import argparse
import json
import math
import os
import platform
import statistics
import subprocess
import tempfile
import sys
import wave

from benchmark_fixtures import python_samples
from benchmark_live import live_samples, live_trial, pad_samples, passive_profile
from benchmark_music import MUSIC_MODES, music_samples, physical_onsets

ROOT = Path(__file__).resolve().parents[1]


def swift_samples(count):
    with tempfile.TemporaryDirectory() as folder:
        subprocess.run(["swift", "test", "-c", "release", "--filter", "PerformanceBenchmarks"],
                       check=True, cwd=ROOT, env=dict(os.environ, MK3_BENCH=str(count), MK3_BENCH_DIR=folder))
        results = {p.stem: json.loads(p.read_text()) for p in Path(folder).glob("*.json")}
    assert set(results) == {"playhead.256", "full.256", "rgb565", "bridge.feedback", "bridge.decodeToApply",
                            "loopback.feedback", "loopback.decodeToApply", "rgb565.dirty",
                            "chord.velocityOn", "chord.off", "chord.retrigger16x2", "led.sessionAndCompare"}
    return results


def stats(values):
    ordered = sorted(values)
    def percentile(p):
        return ordered[math.ceil(len(ordered) * p / 100) - 1]
    return dict(n=len(ordered), p50=percentile(50), p95=percentile(95),
                p99=percentile(99) if len(ordered) >= 1000 else None,
                maximum=ordered[-1], iqr=percentile(75)-percentile(25), jitter=statistics.pstdev(ordered))


def wakeups(value):
    suffix = value[-1].upper()
    if suffix in "KMG":
        return round(float(value[:-1]) * 1000 ** ("KMG".index(suffix) + 1))
    return int(value)


def summarize_resources(resources, launched=False):
    result = {}
    for process, rows in resources.items():
        if len(rows) < 3:
            continue
        # top reports at nominal one-second intervals. Passive runs have no startup phase.
        rows = rows[4:] if launched and len(rows) > 6 else rows[1:]
        delta = wakeups(rows[-1][3]) - wakeups(rows[0][3])
        def mib(value):
            return float(value[:-1]) * {"K": 1/1024, "M": 1, "G": 1024}[value[-1]]
        result[process] = dict(samples=len(rows), mean_cpu=statistics.mean(float(r[0]) for r in rows),
                               peak_mib=max(mib(r[1]) for r in rows), growth_mib=mib(rows[-1][1])-mib(rows[0][1]),
                               peak_threads=max(int(r[2].split("/")[0]) for r in rows),
                               idle_wakeups=delta, wakeups_per_second=delta / (len(rows)-1),
                               mean_power=statistics.mean(float(r[4]) for r in rows))
    return result


def condition_changes(report):
    rows = report["raw"]["rows"]
    issues = [key for key in ("preview", "hid", "panels") if report[key] not in (0, len(rows))]
    if report.get("hardware") is not None:
        for key in ("hid", "panels"):
            if key not in issues and bool(report[key]) != report["hardware"]:
                issues.append(key)
    if report["window"] != "visible" and report["preview"] and "preview" not in issues:
        issues.append("preview")
    return issues


def scenario(args, saved):
    if args.music:
        return dict(mode=args.music, requested=args.count)
    if args.pad_audio:
        return dict(mode="pad-audio", requested=args.hits, thresholds=args.thresholds,
                    velocity_mode=args.velocity_mode)
    if args.resources is not None:
        return dict(mode="resources", seconds=args.resources)
    if args.trace or args.diagnostics:
        return dict(mode="capture" if args.trace else "diagnostics")
    if args.trial:
        raw = saved.get("raw", saved)
        return dict(mode="listener" if raw.get("listenerOnly") else "live", requested=raw["requested"],
                    window=raw["window"], playing=raw["playing"])
    if args.live:
        return dict(mode="listener" if args.listener else "live", requested=args.count, window=args.live,
                    hardware=args.hardware, cadence="50-70ms")
    return dict(mode="python" if args.python_only else "software", requested=args.count)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--save", type=Path)
    parser.add_argument("--compare", type=Path)
    parser.add_argument("--audio-profile", help="Record the audio device, rate and buffer, or 'off'")
    parser.add_argument("--count", type=int)
    parser.add_argument("--hits", type=int, help="Independent count of physical strikes")
    parser.add_argument("--velocity-mode", choices=["firstContact", "fixed", "peak2ms", "peak4ms", "peak8ms"])
    parser.add_argument("--thresholds", nargs=2, type=float, metavar=("TAP_DB", "OUTPUT_DB"), default=[-30, -40])
    parser.add_argument("--fail-above", type=float, metavar="PERCENT",
                        help="Fail if p50 or p95 grows by more than this percent versus --compare")
    parser.add_argument("--listener", action="store_true", help="Exercise the selected-track listener without a forced refresh")
    parser.add_argument("--hardware", action="store_true", help="Include MK3 output in the Live trial (default 40 selections)")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--music", choices=MUSIC_MODES, help="Offline pads or opt-in MK3 Load.als tests")
    mode.add_argument("--pad-audio", type=Path, help="Physical stereo PCM WAV, left strike and right line output")
    mode.add_argument("--resources", type=int, metavar="SECONDS", help="Passively monitor the running host and Live")
    mode.add_argument("--diagnostics", type=Path, help="Analyze hardware commands in an exported diagnostics JSON")
    mode.add_argument("--python-only", action="store_true")
    mode.add_argument("--live", choices=["visible", "minimized", "hidden"], help="Restart the installed host with MK3 Probe.als already open")
    mode.add_argument("--trace", type=Path, nargs="+", help="Captured MK3Live TSV files")
    mode.add_argument("--trial", type=Path, help="Reprocess a saved host trial")
    args = parser.parse_args()
    saved = json.loads(args.trial.read_text()) if args.trial else {}
    profile = saved.get("audio_profile")
    if args.audio_profile is not None:
        if not args.audio_profile.strip() or (profile and profile != args.audio_profile):
            parser.error("Provide a nonempty audio profile matching the saved trial")
        profile = args.audio_profile
    if (args.hardware or args.listener) and not args.live:
        parser.error("--hardware and --listener require --live")
    if args.save and args.compare and args.save.resolve() == args.compare.resolve():
        parser.error("Save the candidate separately from the baseline")
    if args.pad_audio:
        if args.save and args.pad_audio.resolve() == args.save.resolve():
            parser.error("Use a separate JSON output path for the recording analysis")
        if not args.hits or args.hits < 1 or not args.velocity_mode or not profile or args.count is not None:
            parser.error("Use --hits, --velocity-mode and --audio-profile with --pad-audio")
        if not all(-96 <= v <= -1 for v in args.thresholds):
            parser.error("Use thresholds from -96 to -1 dBFS")
    elif args.hits is not None or args.velocity_mode:
        parser.error("--hits and --velocity-mode require --pad-audio")
    if args.music:
        low, high, default, step = {"pads": (1, 10000, 1000, 1), "workload": (10, 10000, 200, 10),
                                    "instruments": (2, 12, 6, 2), "pigments": (2, 12, 4, 1)}[args.music]
        args.count = default if args.count is None else args.count
        if not low <= args.count <= high or args.count % step:
            parser.error(f"Use {low} to {high} in increments of {step}")
        if args.music != "pads" and not profile:
            parser.error("Record the active Live engine with --audio-profile")
    elif args.count is None:
        args.count = 40 if args.hardware else 1000
    minimum = 2 if args.live else 1000
    if not __debug__ or (not args.music and (args.count not in range(minimum, 100001, 2))):
        parser.error("Use a positive even count up to 100000 (software minimum 1000) and enable Python assertions")
    baseline = json.loads(args.compare.read_text()) if args.compare else None
    if baseline and baseline.get("audio_profile") != profile:
        parser.error("Audio profiles differ. Use a baseline with the same engine, device, rate and buffer.")
    if args.fail_above is not None and (not baseline or args.resources is not None or
                                        not math.isfinite(args.fail_above) or args.fail_above < 0):
        parser.error("--fail-above requires a latency baseline and a nonnegative finite percentage")
    expected = scenario(args, saved)
    expected["version"] = saved.get("version", 3) if args.trial else 3
    if baseline is not None:
        if baseline.get("condition_changes") or baseline.get("raw", {}).get("error") or any(baseline.get("missing", {}).values()):
            parser.error("Use a complete baseline with stable conditions and no missing timestamps")
        mismatch = [k for k, v in expected.items() if baseline.get(k) != v]
        if mismatch:
            parser.error("Baseline mismatch: " + ", ".join(mismatch))
    report = dict(**expected, platform=platform.platform(), python=platform.python_version(),
                  audio_profile=profile,
                  revision=subprocess.check_output(["git", "describe", "--always", "--dirty"], cwd=ROOT, text=True).strip())
    if args.resources is not None:
        if args.resources < 10:
            parser.error("Measure at least 10 seconds")
        raw = passive_profile(args.resources)
        report.update(raw=raw, resources=summarize_resources(raw))
        if len(report["resources"]) != 2:
            parser.error("Missing Live or host samples")
        if args.save:
            args.save.parent.mkdir(parents=True, exist_ok=True)
            args.save.write_text(json.dumps(report, indent=2) + "\n")
        for process, values in report["resources"].items():
            for key, value in values.items():
                delta = f"  Δ {value - baseline['resources'][process][key]:+.2f}" if baseline else ""
                print(f"{process:12} {key:16} {value:8.2f}{delta}")
        return
    if args.music:
        try:
            samples = music_samples(args.music, args.count)
        except subprocess.CalledProcessError as exc:
            raise SystemExit("Music trial failed. See the build or test failure above.") from exc
    elif args.pad_audio:
        try:
            delays, report["raw"], report["missing"] = physical_onsets(args.pad_audio, args.hits, args.thresholds)
        except (ValueError, EOFError, OSError, wave.Error) as exc:
            parser.error(str(exc))
        report["rate"] = report["raw"]["rate"]
        print("Physical recording checks", report["missing"])
        samples = {"strike.audio": delays} if delays else {}
    elif args.diagnostics:
        samples = {}
        rejected = 0
        for row in json.loads(args.diagnostics.read_text())["commandTimings"]:
            if "hardwareReceivedNs" not in row:
                continue
            if not row.get("ok"):
                rejected += 1
                continue
            for name, start, end in (("dispatch", "hardwareReceivedNs", "sentNs"),
                                     ("queue", "arrivedNs", "applyNs"), ("apply", "applyNs", "finishNs"),
                                     ("reply", "hardwareReceivedNs", "returnedNs")):
                if start in row and end in row and row[end] >= row[start]:
                    samples.setdefault(row["action"] + "." + name, []).append(row[end] - row[start])
        if not samples:
            parser.error("No timed hardware commands in report")
        report["rejected"] = rejected
        print("Rejected commands", rejected)
    elif args.live or args.trial:
        if args.trial:
            data = saved.get("raw", saved)
        else:
            data = live_trial(args.count, args.live, args.hardware, args.listener)
        if not data["rows"]:
            parser.error(data.get("error", "No trials captured"))
        samples = live_samples(data)
        lower, upper = data["offset_bounds_ns"]
        if upper < lower:
            print("Warning: inconsistent clock bounds, cross-clock estimates suppressed.", file=sys.stderr)
        else:
            report["offset_uncertainty_ns"] = (upper - lower) / 2
            print(f"Clock offset uncertainty ±{(upper-lower)/2e6:.3f} ms")
        report.update(playing=data["playing"], raw=data, resources=summarize_resources(data.get("resources", {}), launched=True))
        for key in ("hardware", "cadence"):
            if key in data:
                report[key] = data[key]
        for key in ("preview", "hid", "panels"):
            report[key] = sum(row[key] for row in data["rows"])
        report["condition_changes"] = condition_changes(report)
        print("Preview, HID, panels active", report["preview"], report["hid"], report["panels"])
        for name, summary in report["resources"].items():
            print(name, {k: round(v, 2) for k, v in summary.items()})
        missing = {"uncompleted": data["requested"] - len(data["rows"])}
        for row in data["rows"]:
            expected = ["state"]
            if data.get("listenerOnly"):
                expected.append("selectionNs")
            if row["hid"]:
                expected.extend(["ledGenerated", "ledWritten"])
            if row["panels"]:
                expected.append("usb0")
            if row["preview"] or row["panels"]:
                expected.append("rendered")
            for stage in expected:
                missing[stage] = missing.get(stage, 0) + int(stage not in row)
        report["missing"] = missing
        print("Missing stage timestamps", missing)
    elif args.trace:
        modes = set()
        samples, unmatched = pad_samples(args.trace, modes)
        report["velocity_modes"] = sorted(modes)
        print("Velocity modes", sorted(modes))
        if not samples:
            parser.error("No matched pad events")
        if baseline and (len(modes) != 1 or "unknown" in modes or baseline.get("velocity_modes") != sorted(modes)):
            parser.error("Capture comparisons require the same single known velocity mode")
        report["unmatched_edges"] = unmatched
        print("Unmatched HID edges", unmatched)
    else:
        samples = {} if args.python_only else swift_samples(args.count)
        samples.update(python_samples(args.count))
        assert all(len(values) == args.count for values in samples.values())
    report["samples_ns"] = samples
    report["stats_ns"] = {key: stats(values) for key, values in samples.items()}
    if args.save:
        args.save.parent.mkdir(parents=True, exist_ok=True)
        args.save.write_text(json.dumps(report, separators=(",", ":")) + "\n")
    if baseline and any(baseline.get(k) != report.get(k) for k in
                        ("playing", "preview", "hid", "panels", "hardware", "cadence", "rate")):
        parser.error("Benchmark scenarios or conditions differ")
    if baseline and set(baseline["stats_ns"]) != set(samples):
        parser.error("Benchmark metrics differ")
    regressions = []
    print(f"{'Scenario (µs)':26} {'n':>6} {'p50':>10} {'p95':>10} {'p99':>10} {'max':>10} {'jitter':>10} {'IQR':>10}",
          " p50 Δ    p95 Δ" if baseline else "")
    for name, row in sorted(report["stats_ns"].items()):
        delta = ""
        if baseline and name in baseline["stats_ns"]:
            old = baseline["stats_ns"][name]
            if args.fail_above is not None:
                for key in ("p50", "p95"):
                    if old[key] and row[key] > old[key] * (1 + args.fail_above / 100):
                        regressions.append(name + "." + key)
            delta = " ".join(f"{row[k]/old[k]-1:+8.1%}" if old[k] else "     n/a" for k in ("p50", "p95"))
        values = " ".join(f"{row[k]/1000:10.2f}" if row[k] is not None else "         —"
                          for k in ("p50", "p95", "p99", "maximum", "jitter", "iqr"))
        print(f"{name:26} {row['n']:6} {values} {delta}")
    if report.get("condition_changes"):
        raise SystemExit("Inconsistent trial conditions: " + ", ".join(report["condition_changes"]))
    if regressions:
        raise SystemExit("Regression threshold exceeded: " + ", ".join(regressions))
    if any(report.get("missing", {}).values()):
        raise SystemExit(report["raw"].get("error", "Incomplete feedback, see missing timestamps"))
    if report.get("raw", {}).get("error"):
        raise SystemExit(report["raw"]["error"])


if __name__ == "__main__":
    main()
