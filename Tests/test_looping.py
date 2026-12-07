"""Fixed-length takes, overdub after a take, quantize settings and take progress."""
import unittest
from types import SimpleNamespace as Obj

from MK3Live.looping import Looper


class Slot:
    def __init__(self):
        self.clip = None
        self.has_clip = False
        self.is_triggered = False
        self.fired = []

    def fire(self, **kwargs):
        self.fired.append(kwargs)


class OldSlot(Slot):
    def fire(self):  # A Live build without fixed-length recording.
        self.fired.append({})


def song(**fields):
    return Obj(**dict(dict(signature_numerator=4, signature_denominator=4, tempo=120.0, is_playing=True,
                           session_record=False, midi_recording_quantization=0), **fields))


class LooperTests(unittest.TestCase):
    def setUp(self):
        self.looper = Looper()
        self.song = song()
        self.slot = Slot()
        self.track = Obj(name="Drums")

    def test_fixed_length_take_then_overdub(self):
        self.looper.bars = 4
        ok, message = self.looper.record(self.song, self.slot, self.track)
        self.assertTrue(ok)
        self.assertEqual(self.slot.fired, [dict(record_length=16.0)])
        self.assertEqual(message, "Recording 4 bars into Drums")
        # Still recording: nothing changes.
        self.slot.clip, self.slot.has_clip = Obj(is_recording=True, is_playing=True), True
        self.assertFalse(self.looper.tick(self.song))
        # The take ends and loops: overdub turns on, once.
        self.slot.clip.is_recording = False
        self.assertTrue(self.looper.tick(self.song))
        self.assertTrue(self.song.session_record)
        self.assertIsNone(self.looper.pending)

    def test_play_only_after_a_take_when_overdub_is_off(self):
        self.looper.apply_setting(dict(action="loop.overdub"), self.song)
        self.looper.record(self.song, self.slot, self.track)
        self.assertIsNone(self.looper.pending)

    def test_rec_finishes_a_take_and_stops_overdub(self):
        self.slot.clip, self.slot.has_clip = Obj(is_recording=True, is_overdubbing=False), True
        self.assertEqual(self.looper.record(self.song, self.slot, self.track), (True, "Take finished · looping"))
        self.assertEqual(self.slot.fired, [{}])
        self.slot.clip = Obj(is_recording=True, is_overdubbing=True)
        self.song.session_record = True
        self.assertEqual(self.looper.record(self.song, self.slot, self.track), (True, "Overdub off"))
        self.assertFalse(self.song.session_record)
        self.assertEqual(len(self.slot.fired), 1)

    def test_open_length_and_older_live_builds(self):
        self.looper.apply_setting(dict(action="loop.length", bars=0), self.song)
        self.assertEqual(self.looper.record(self.song, self.slot, self.track), (True, "Recording into Drums"))
        self.assertEqual(self.slot.fired, [{}])
        self.looper.bars = 2
        old = OldSlot()
        self.assertEqual(self.looper.record(self.song, old, self.track), (True, "Recording into Drums"))
        self.assertIsNone(self.looper.pending)

    def test_trigger_session_record_fallback_when_slot_fire_rejects_record_length(self):
        triggered = []
        self.song.trigger_session_record = lambda beats: triggered.append(beats)
        self.looper.bars = 4
        old = OldSlot()
        ok, message = self.looper.record(self.song, old, self.track)
        self.assertTrue(ok)
        self.assertEqual(triggered, [16.0])
        self.assertEqual(old.fired, [])
        self.assertEqual(message, "Recording 4 bars into Drums")
        self.assertIsNotNone(self.looper.pending)

    def test_quantize_settings_and_messages(self):
        calls = []
        clip = Obj(name="Beat", is_midi_clip=True, quantize=lambda grid, amount: calls.append((grid, amount)))
        self.assertEqual(self.looper.quantize(clip), (True, "Quantized Beat · 1/16 · 100%"))
        self.looper.apply_setting(dict(action="clip.grid", index=1), self.song)
        self.looper.apply_setting(dict(action="clip.triplet"), self.song)
        self.looper.apply_setting(dict(action="clip.strength"), self.song)
        self.assertEqual(self.looper.quantize(clip), (True, "Quantized Beat · 1/8T · 50%"))
        self.assertEqual(calls, [(5, 1.0), (3, 0.5)])
        self.assertEqual(self.looper.apply_setting(dict(action="clip.grid", index=3), self.song)[1], "Quantize grid 1/32")
        self.assertFalse(self.looper.triplet, "1/32 has no triplet")
        self.assertEqual(self.looper.quantize(None), (False, "Select a MIDI clip to quantize"))
        ok, message = self.looper.apply_setting(dict(action="clip.record_quantize"), self.song)
        self.assertEqual((ok, message, self.song.midi_recording_quantization), (True, "Record quantize 1/32", 8))
        self.assertTrue(self.looper.state(self.song)["recordQuantize"])
        self.looper.apply_setting(dict(action="clip.record_quantize"), self.song)
        self.assertEqual(self.song.midi_recording_quantization, 0)
        self.assertFalse(self.looper.apply_setting(dict(action="loop.length", bars=3), self.song)[0])

    def test_take_progress(self):
        self.assertIsNone(self.looper.take(self.slot))
        self.slot.is_triggered = True
        self.assertEqual(self.looper.take(self.slot)["state"], "waiting")
        self.slot.is_triggered = False
        self.slot.clip, self.slot.has_clip = Obj(is_recording=True, is_overdubbing=False, loop_start=0.0,
                                                 playing_position=5.5, loop_end=8.0), True
        self.assertEqual(self.looper.take(self.slot, 4.0), dict(state="recording", pos=5.5, length=8.0, bar=4.0))
        self.slot.clip.is_overdubbing = True
        self.assertEqual(self.looper.take(self.slot, 4.0)["state"], "overdub")
        self.slot.clip.is_recording = self.slot.clip.is_overdubbing = False
        self.assertIsNone(self.looper.take(self.slot))


if __name__ == "__main__":
    unittest.main()
