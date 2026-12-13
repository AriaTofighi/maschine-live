from array import array
from pathlib import Path
import runpy
import sys
import tempfile
import unittest
import wave

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from benchmark_music import physical_onsets


class StrikeTests(unittest.TestCase):
    def record(self, left, right, width=2):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        path = Path(temp.name) / "physical.wav"
        samples = array("h", [0]) * 96000
        for channel, positions in enumerate((left, right)):
            for frame in positions:
                for i in range(3):
                    samples[2*(frame+i)+channel] = -18000
        with wave.open(str(path), "wb") as stream:
            stream.setparams((2, width, 48000, 48000, "NONE", "PCM"))
            stream.writeframes(b"".join((n << ((width-2)*8)).to_bytes(width, "little", signed=True) for n in samples))
        return path

    def test_exact_sample_delay_for_pcm_widths(self):
        for width in (2, 3, 4):
            path = self.record([15000, 32000], [15240, 32480], width)
            times, raw, errors = physical_onsets(path, 2, [-30, -40])
            self.assertEqual(times, [5000000, 10000000])
            self.assertEqual(raw["rate"], 48000)
            self.assertFalse(any(errors.values()))

    def test_missing_response_does_not_shift_following_strikes(self):
        path = self.record([15000, 32000], [32600, 45000])
        times, _, errors = physical_onsets(path, 2, [-30, -40])
        self.assertEqual(times, [12500000])
        self.assertEqual(errors["missing_audio"], 1)
        self.assertEqual(errors["extra_audio"], 1)

    def test_rejects_noise_and_flags_bleed(self):
        with self.assertRaises(ValueError):
            physical_onsets(self.record([10], [200]), 1, [-30, -40])
        _, _, errors = physical_onsets(self.record([15000], [15000]), 2, [-30, -40])
        self.assertEqual(errors["simultaneous_edges"], 1)
        self.assertEqual(errors["strike_count_error"], 1)

    def test_fixture_is_silent_unarmed_and_has_arrangement_content(self):
        build = runpy.run_path(str(ROOT / "scripts/build-fixtures.py"))
        core = build["CORE"]
        if not (core / "Templates/Quick Start Beat.als").exists():
            self.skipTest("Live template is not installed")
        with tempfile.TemporaryDirectory() as folder:
            build["build_workload"](core, Path(folder))
            song = build["read"](Path(folder) / "MK3 Load.als").find("LiveSet")
        for bus in ("MainTrack", "PreHearTrack"):
            self.assertEqual(song.find(bus + "/DeviceChain/Mixer/Volume/Manual").get("Value"), "0")
        tracks = song.findall("Tracks/MidiTrack")
        ids = [e.get("Id") for e in song.iter() if e.get("Id") and
               (e.tag == "Pointee" or e.tag.endswith("Target") or e.tag.startswith("ControllerTargets."))]
        self.assertEqual(len(ids), len(set(ids)))
        self.assertEqual(len(tracks), 8)
        self.assertEqual(len(song.findall(".//ArrangerAutomation/Events/MidiClip")), 3)
        for track in tracks:
            self.assertEqual(track.find("DeviceChain/MainSequencer/Recorder/IsArmed").get("Value"), "false")
            self.assertEqual(track.find("DeviceChain/MainSequencer/MonitoringEnum").get("Value"), "2")
        for track in tracks[4:]:
            self.assertFalse(list(track.find(build["DEVICES"])))
