import json
import io
from contextlib import redirect_stderr, redirect_stdout
from unittest.mock import patch
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts"))
from benchmark_live import resource_samples
from benchmark import condition_changes, main, live_samples, pad_samples, stats, summarize_resources


class BenchmarkTests(unittest.TestCase):
    def test_profile_mismatch_blocks_live_restart_and_relabelling(self):
        with tempfile.TemporaryDirectory() as folder, patch("benchmark.live_trial") as start:
            baseline = Path(folder) / "baseline.json"
            baseline.write_text(json.dumps({"audio_profile": "off"}))
            for option, message in [(["--compare", str(baseline), "--live", "hidden"], "Audio profiles differ"),
                                    (["--trial", str(baseline)], "matching the saved trial")]:
                errors = io.StringIO()
                with patch.object(sys, "argv", ["benchmark", "--audio-profile", "48k 64", *option]), redirect_stderr(errors):
                    with self.assertRaises(SystemExit):
                        main()
                self.assertIn(message, errors.getvalue())
            start.assert_not_called()

    def test_incompatible_baseline_fails_before_restart_or_monitor(self):
        with tempfile.TemporaryDirectory() as folder, patch("benchmark.live_trial") as start, patch("benchmark.passive_profile") as monitor:
            baseline = Path(folder) / "baseline.json"
            for option, expected in [(["--live", "hidden"], dict(mode="live", requested=200, window="hidden",
                                                               hardware=False, cadence="50-70ms")),
                                     (["--resources", "60"], dict(mode="resources", seconds=30))]:
                baseline.write_text(json.dumps(dict(expected, version=3)))
                errors = io.StringIO()
                with patch.object(sys, "argv", ["benchmark", "--compare", str(baseline), *option]), redirect_stderr(errors):
                    with self.assertRaises(SystemExit):
                        main()
                self.assertIn("Baseline mismatch", errors.getvalue())
            start.assert_not_called()
            monitor.assert_not_called()

    def test_passive_wakeup_rate_and_abbreviated_counters(self):
        data = [["1", "100M", "2", str(i) + "K", "3"] for i in range(10)]
        row = summarize_resources({"host": data})["host"]
        self.assertEqual(row["samples"], 9)
        self.assertEqual(row["wakeups_per_second"], 1000)
        self.assertEqual(summarize_resources({"host": data}, launched=True)["host"]["samples"], 6)

    def test_capture_tracks_modes_at_each_strike(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "pads.tsv"
            path.write_text("uptime_ns\tkind\tindex\tvalue\tspan\n"
                            "0\tvelocityMode\t0\t3\t0\n1\tpad\t2\t500\t1\n2\tpadMidiSent\t2\t60\t144\n"
                            "3\tvelocityMode\t0\t0\t0\n4\tpad\t3\t500\t1\n5\tpadMidiSent\t3\t64\t144\n")
            modes = set()
            self.assertEqual(pad_samples([path], modes), ({"pad.on": [1, 1]}, 0))
            self.assertEqual(modes, {"fixed", "peak4ms"})

    def test_exit_before_report_stops_resource_monitor(self):
        with patch("benchmark_live.subprocess.Popen") as monitor, patch("benchmark_live.os.kill", side_effect=ProcessLookupError):
            monitor.return_value.poll.return_value = None
            with self.assertRaisesRegex(SystemExit, "exited before publishing"):
                resource_samples("17", "19", float("inf"), Path("/nonexistent/trial.json"))
            monitor.return_value.terminate.assert_called_once()
            monitor.return_value.wait.assert_called_once()

    def test_threshold_applies_to_tail_and_saves_candidate(self):
        with tempfile.TemporaryDirectory() as folder:
            baseline = Path(folder) / "baseline.json"
            candidate = Path(folder) / "candidate.json"
            baseline.write_text(json.dumps(dict(version=3, mode="python", requested=1000,
                                                stats_ns={"case": stats([100] * 1000)})))
            argv = ["benchmark", "--python-only", "--compare", str(baseline), "--save", str(candidate), "--fail-above", "10"]
            with patch.object(sys, "argv", argv), redirect_stdout(io.StringIO()), patch("benchmark.python_samples") as run:
                run.return_value = {"case": [100] * 900 + [120] * 100}
                with self.assertRaisesRegex(SystemExit, "case.p95"):
                    main()
            self.assertEqual(json.loads(candidate.read_text())["stats_ns"]["case"]["p95"], 120)

    def test_inconsistent_preview_or_hardware_invalidates_trial(self):
        report = dict(window="hidden", raw={"rows": [{}, {}]}, preview=0, hid=0, panels=0, hardware=False)
        self.assertEqual(condition_changes(report), [])
        self.assertEqual(condition_changes(dict(report, preview=1)), ["preview"])
        self.assertEqual(condition_changes(dict(report, hardware=True)), ["hid", "panels"])

    def test_percentiles_and_jitter(self):
        row = stats(list(reversed(range(1, 1001))))
        self.assertEqual([row[k] for k in ("p50", "p95", "p99", "maximum")], [500, 950, 990, 1000])
        self.assertEqual(row["iqr"], 500)
        self.assertIsNone(stats([1, 1])["p99"])
        self.assertEqual(stats([1, 1])["jitter"], 0)

    def test_clock_offsets_do_not_change_same_clock_measurements(self):
        row = dict(input=101, state=200, sentNs=130, arrivedNs=30, returnedNs=145, applyNs=34,
                   selectionNs=40, finishNs=45, published=50, usb0=210)
        samples = live_samples(dict(requested=1, rows=[row], offset=100))
        self.assertEqual(samples["input.state"], [99])
        self.assertEqual(samples["input.liveFinish.est"], [44])
        self.assertEqual(samples["publish.state.est"], [50])
        self.assertEqual(samples["selection.usb0.est"], [70])
        self.assertEqual(samples["selection.state.est"], [60])
        self.assertEqual(samples["live.queue"], [4])
        self.assertNotIn("state.usb1", samples)
        self.assertNotIn("publish.state.est", live_samples(dict(requested=1, rows=[dict(row, sentNs=140)], offset=999)))

    def test_interleaved_strikes_chords_and_unmatched_edges(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / "capture.tsv"
            path.write_text("uptime_ns\tkind\tindex\tvalue\tspan\n"
                            "1\tpad\t2\t400\t1\n2\tpad\t3\t300\t1\n3\tpad\t4\t350\t1\n"
                            "5\tpadMidiSent\t3\t60\t144\n6\tpadMidiSent\t3\t64\t144\n"
                            "9\tpadMidiSent\t2\t62\t144\n10\tpad\t2\t0\t2\n11\tpadMidiSent\t2\t62\t128\n")
            self.assertEqual(pad_samples([path]), ({"pad.on": [3, 8], "pad.off": [1]}, 1))

    def test_resource_summary_discards_initial_top_sample(self):
        data = [["0", "1G", "4", "1", "0"], ["2", "1G", "6/1", "10", "3"], ["3", "900M", "5", "23", "4"]]
        row = summarize_resources({"host": data})["host"]
        self.assertEqual(row["mean_cpu"], 2.5)
        self.assertEqual(row["growth_mib"], -124)
        self.assertEqual(row["idle_wakeups"], 13)
