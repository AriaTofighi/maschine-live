#!/usr/bin/env python3
"""Analyze raw pad samples exported by MK3Live's Input Capture."""
import argparse
from bisect import bisect_left, bisect_right
from collections import defaultdict
from dataclasses import dataclass
import math
from pathlib import Path
from typing import Optional


NS_PER_MS = 1_000_000
HEADER = "uptime_ns\tkind\tindex\tvalue\tspan"


def read_trace(stream):
    pads = [[] for _ in range(16)]
    if stream.readline().rstrip("\r\n") != HEADER:
        raise ValueError(f"expected TSV header {HEADER!r}")
    previous = -1
    for line_number, line in enumerate(stream, 2):
        try:
            timestamp, kind, index, value, span = line.rstrip("\r\n").split("\t")
            timestamp, index, value, _ = map(int, (timestamp, index, value, span))
            if timestamp < 0 or timestamp < previous:
                raise ValueError("expected nonnegative, nondecreasing uptime_ns")
            previous = timestamp
            if kind == "pad":
                if not (0 <= index < 16 and 0 <= value <= 4095):
                    raise ValueError("pad index must be 0..15 and pressure 0..4095")
                pads[index].append((timestamp, value))
        except ValueError as error:
            raise ValueError(f"line {line_number}: {error}") from error
    return pads


def printed(hid):
    return 1 + 4 * (3 - hid // 4) + hid % 4


def quantile(values, fraction):
    """Nearest-rank percentile, preserving observed pressures and intervals."""
    return sorted(values)[max(0, math.ceil(len(values) * fraction) - 1)]


@dataclass
class Hit:
    onset: int
    contact: int
    peak: int
    peak_time: int
    peak2: int
    peak4: int
    release_level: Optional[int] = None


def replay(samples, press, release, rearm_ns):
    hits, gaps, spacing = [], [], []
    active = None
    released_at = None
    previous = None
    for time, value in samples:
        if active is not None:
            spacing.append(time - previous)
            if value <= release:
                active.release_level = value
                active = None
                released_at = time
            else:
                if value > active.peak:
                    active.peak, active.peak_time = value, time
                elapsed = time - active.onset
                if elapsed < 2 * NS_PER_MS:
                    active.peak2 = max(active.peak2, value)
                if elapsed < 4 * NS_PER_MS:
                    active.peak4 = max(active.peak4, value)
        elif value >= press:
            active = Hit(time, value, value, time, value, value)
            hits.append(active)
            if released_at is not None and time - released_at <= rearm_ns:
                gaps.append(time - released_at)
        previous = time
    return hits, gaps, spacing


def threshold_trial(complete):
    if len(complete) < 3:
        return "-"
    low = quantile([hit.release_level for hit in complete], 0.95)
    high = quantile([hit.contact for hit in complete], 0.10)
    gap = high - low
    return f"{low + math.ceil(2 * gap / 3)}/{low + gap // 3}"


def excursion_peaks(samples, floor):
    """One peak per run of samples above the floor, including capture edges."""
    peaks = []
    peak = None
    for time, value in samples:
        if value <= floor:
            if peak is not None:
                peaks.append(peak)
                peak = None
        elif peak is None or value > peak[1]:
            peak = (time, value)
    if peak is not None:
        peaks.append(peak)
    return peaks


def crosstalk(pads, press, floor, window_ns, ratio):
    peaks = [excursion_peaks(samples, floor) for samples in pads]
    strong = [[peak for peak in group if peak[1] >= press] for group in peaks]
    times = [[time for time, _ in group] for group in strong]
    pairs = defaultdict(list)
    for hid, group in enumerate(peaks):
        neighbors = [i for i in range(16)
                     if abs(i // 4 - hid // 4) + abs(i % 4 - hid % 4) == 1]
        for time, weak in group:
            if weak > 4095 * ratio:
                continue
            best = None
            for neighbor in neighbors:
                start = bisect_left(times[neighbor], time - window_ns)
                stop = bisect_right(times[neighbor], time + window_ns)
                for i in range(start, stop):
                    other_time, other = strong[neighbor][i]
                    if weak <= other * ratio:
                        candidate = (abs(time - other_time), -other, neighbor)
                        if best is None or candidate < best:
                            best = candidate
            if best is not None:
                delta, _, source = best
                pairs[source, hid].append((delta, weak))
    return pairs


def median_ms(intervals):
    if not intervals:
        return "-"
    return f"{quantile(intervals, 0.5) / NS_PER_MS:.3f}"


def report(pads, args):
    count = sum(map(len, pads))
    print(f"{count} raw pad samples | press >= {args.press} | release <= {args.release}")
    if not count:
        print("No pad samples in capture.")
        return
    print("\nPressure (0..4095), replay starting with all pads up")
    print("HID Pad Row Col Samples  Min  P50  P95  Max  Presses Releases  Fast  Gap_ms  Trial P/R")
    timing = []
    for hid, samples in enumerate(pads):
        hits, gaps, spacing = replay(samples, args.press, args.release,
                                     args.retrigger_ms * NS_PER_MS)
        complete = [hit for hit in hits if hit.release_level is not None]
        values = [value for _, value in samples]
        distribution = [quantile(values, q) for q in (0, .5, .95, 1)] if values else ["-"] * 4
        row, col = divmod(hid, 4)
        print(f"{hid:3} {printed(hid):3} {row + 1:3} {col + 1:3} {len(values):7} "
              + " ".join(f"{v:>4}" for v in distribution)
              + f" {len(hits):8} {len(complete):8} {len(gaps):5} {median_ms(gaps):>7} "
                f"{threshold_trial(complete):>10}")
        if hits:
            timing.append((hid, complete, spacing))
    print("Rows run top to bottom. Presses exceeding releases indicate a pad down at capture end.")
    print(f"Fast = same-pad release to next press within {args.retrigger_ms:g} ms. "
          "Gap_ms is their median. Fast rolls can also qualify.")
    print("Trial press/release split the gap from p95 release level to p10 first-contact pressure")
    print("at 2/3 and 1/3. Requires 3 completed presses under the replay thresholds.")
    print("Include soft hits and replay lower thresholds to check for missed ghost notes.")

    if timing:
        print("\nVelocity windows and timing (per-pad medians)")
        print("Pad  Active sample gap_ms  Complete  Rise_ms  Contact  Peak<2ms  Peak<4ms")
        for hid, hits, spacing in timing:
            rise = [hit.peak_time - hit.onset for hit in hits]
            levels = [quantile([getattr(hit, field) for hit in hits], .5)
                      for field in ("contact", "peak2", "peak4")] if hits else ["-"] * 3
            print(f"{printed(hid):3} {median_ms(spacing):>21} {len(hits):9} {median_ms(rise):>8}"
                  f" {levels[0]:>8} {levels[1]:>9} {levels[2]:>9}")
        print("Gap uses successive samples while down. Rise runs from threshold crossing to first maximum.")
    pairs = crosstalk(pads, args.press, args.floor, args.neighbor_ms * NS_PER_MS, args.ratio)
    print(f"\nNeighboring-pad crosstalk candidates (printed pads, shared edge, peak gap <= "
          f"{args.neighbor_ms:g} ms)")
    print(f"Each excursion above {args.floor} uses its first maximum. A weak peak <= "
          f"{args.ratio:g} × a neighbor peak is paired with its closest qualifying peak >= {args.press}.")
    if pairs:
        print("Source -> Neighbor  Pairs  Weak>=press  Weak max  Median gap_ms")
        for (source, neighbor), events in sorted(pairs.items()):
            weak = [v for _, v in events]
            deltas = [d for d, _ in events]
            print(f"{printed(source):6} -> {printed(neighbor):8} {len(weak):6} "
                  f"{sum(v >= args.press for v in weak):12} {max(weak):9} {median_ms(deltas):>14}")
        print("Check repeated pairs against isolated strikes. Intentional adjacent hits can also qualify.")
    else:
        print("No qualifying pairs.")


def main():
    parser = argparse.ArgumentParser(
        description=__doc__, formatter_class=argparse.ArgumentDefaultsHelpFormatter,
        epilog="Example: python3 scripts/analyze-pad-trace.py mk3-input.tsv --press 300")
    parser.add_argument("trace", type=Path, nargs="?", help="TSV path (omit for the newest saved capture)")
    parser.add_argument("--press", type=int, default=256, help="press threshold")
    parser.add_argument("--release", type=int, default=180, help="release threshold")
    parser.add_argument("--retrigger-ms", type=float, default=10, help="maximum release-to-press gap")
    parser.add_argument("--neighbor-ms", type=float, default=4, help="maximum adjacent peak separation")
    parser.add_argument("--floor", type=int, default=0, help="neighbor excursion ends at or below this pressure")
    parser.add_argument("--ratio", type=float, default=.25, help="maximum weak/strong peak ratio")
    args = parser.parse_args()
    if not 0 <= args.release < args.press <= 4095:
        parser.error("expected 0 <= release < press <= 4095")
    if not 0 <= args.floor < args.press or not 0 < args.ratio < 1:
        parser.error("expected 0 <= floor < press and 0 < ratio < 1")
    if any(not math.isfinite(w) or w < 0 for w in (args.retrigger_ms, args.neighbor_ms)):
        parser.error("time windows must be finite and nonnegative")
    path = args.trace
    try:
        if path is None:
            directory = Path.home() / "Library/Application Support/MK3Live/Captures"
            path = max(directory.glob("mk3-input-*.tsv"),
                       key=lambda p: (p.stat().st_mtime_ns, p.name), default=None)
            if path is None:
                parser.exit(1, f"No captures in {directory}. Use Start Capture and Stop Capture in Diagnostics.\n")
            print(f"Reading {path}")
        with path.open(encoding="utf-8-sig") as stream:
            pads = read_trace(stream)
    except (OSError, ValueError) as error:
        parser.exit(1, f"{parser.prog}: {path or directory}: {error}\n")
    report(pads, args)


if __name__ == "__main__":
    main()
