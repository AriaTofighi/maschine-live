import io
import os
from contextlib import redirect_stdout
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[1] / "scripts" / "analyze-pad-trace.py"
analysis = runpy.run_path(str(SCRIPT))
MS = 1_000_000
HEADER = "uptime_ns\tkind\tindex\tvalue\tspan\n"


class PadTraceTests(unittest.TestCase):
    def test_default_reads_newest_autosave(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(Path, "home", return_value=Path(tmp)):
            directory = Path(tmp) / "Library/Application Support/MK3Live/Captures"
            directory.mkdir(parents=True)
            older = directory / "mk3-input-older.tsv"
            older.write_text("invalid")
            os.utime(older, (1, 1))
            newest = directory / "mk3-input-newer.tsv"
            newest.write_text(HEADER + "5\tpad\t0\t1\t0")
            output = io.StringIO()
            with patch.object(sys, "argv", [str(SCRIPT)]), redirect_stdout(output):
                analysis["main"]()
            self.assertIn(str(newest), output.getvalue())
            self.assertIn("1 raw pad samples | press >= 120 | release <= 75", output.getvalue())

    def test_export_reader_preserves_raw_zeros_and_ignores_other_kinds(self):
        pads = analysis["read_trace"](io.StringIO(
            HEADER + "10\tpad\t0\t0\t0\n10\tmidiSent\t36\t100\t144\n"
            "12\tknob\t2\t-3\t1024\n15\tframeWritten\t1\t1\t0\n17\tpad\t15\t4095\t0"))
        self.assertEqual(pads[0], [(10, 0)])
        self.assertEqual(pads[15], [(17, 4095)])
        self.assertEqual(sum(map(len, pads)), 2)
        self.assertEqual([analysis["printed"](i) for i in (0, 3, 12, 15)], [13, 16, 1, 4])

    def test_replay_boundaries_and_incomplete_tail(self):
        values = [255, 256, 300, 400, 500, 600, 181, 180, 180, 256]
        hits, gaps, spacing = analysis["replay"](
            list(enumerate(values)), 256, 180, 2)
        self.assertEqual((len(hits), gaps, spacing), (2, [2], [1] * 6))
        self.assertEqual(hits[0].release_level, 180)
        self.assertIsNone(hits[1].release_level)
        self.assertEqual(analysis["threshold_trial"](hits[:1]), "-")

    def test_velocity_windows_end_before_deadline(self):
        values = [256, 400, 800, 1200, 1800, 0] * 3
        hits, _, _ = analysis["replay"](
            [(i * MS, v) for i, v in enumerate(values)], 256, 180, MS)
        self.assertEqual((hits[0].contact, hits[0].peak2, hits[0].peak4, hits[0].peak),
                         (256, 400, 1200, 1800))
        self.assertEqual(hits[0].peak_time, 4 * MS)
        self.assertEqual(analysis["threshold_trial"](hits), "171/85")

    def test_neighbor_peaks_include_subthreshold_and_either_order(self):
        pads = [[] for _ in range(16)]
        pads[3] = [(2, 2000), (3, 0)]
        pads[2] = [(0, 40), (1, 80), (2, 0), (4, 500), (5, 0), (8, 50)]
        pads[4] = [(2, 50)]   # Across row break.
        pads[6] = [(2, 50)]   # Diagonal.
        pads[7] = [(2, 1000)]  # Plausible chord with pad 3.
        pairs = analysis["crosstalk"](pads, 256, 0, 2, .25)
        self.assertEqual(pairs[3, 2], [(1, 80), (2, 500)])
        self.assertNotIn((3, 4), pairs)
        self.assertNotIn((3, 6), pairs)
        self.assertNotIn((3, 7), pairs)
        # The weak pad 6 peak has multiple qualifying sources and is counted once.
        self.assertEqual(sum(len(v) for (s, n), v in pairs.items() if n == 6), 1)

    def test_cli_export_help_errors_and_empty_capture(self):
        def run(*args):
            return subprocess.run([sys.executable, str(SCRIPT), *args],
                                  capture_output=True, text=True)

        self.assertIn("Example: python3 scripts/analyze-pad-trace.py", run("--help").stdout)
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "mk3-input.tsv"
            path.write_text(HEADER + "120\tframeQueued\t0\t1\t0\n")
            self.assertIn("No pad samples", run(path).stdout)
            path.write_text(HEADER + "0\tpad\t12\t300\t0\n100\tpad\t12\t180\t0\n"
                            "1000\tpad\t12\t299\t0\n1100\tpad\t12\t0\t0\n")
            result = run(path, "--press", "300", "--release", "180")
            self.assertEqual(result.returncode, 0, result.stderr)
            row = next(line.split() for line in result.stdout.splitlines()
                       if line.split()[:4] == ["12", "1", "4", "1"])
            self.assertEqual(row[4:], ["4", "0", "180", "300", "300", "1", "1", "0", "-", "-"])
            self.assertNotEqual(run(path, "--press", "75").returncode, 0)
            self.assertNotEqual(run(path, "--neighbor-ms", "nan").returncode, 0)
            for bad in ["1\tpad\t16\t500\t0", "1\tpad\t1\t4096\t0", "malformed",
                        "2\tpad\t0\t1\t0\n1\tpad\t0\t1\t0"]:
                with self.subTest(bad=bad):
                    path.write_text(HEADER + bad)
                    result = run(path)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("line ", result.stderr)
            path.write_text("index\tvalue\n0\t500")
            self.assertIn("expected TSV header", run(path).stderr)
