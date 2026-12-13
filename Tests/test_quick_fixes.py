"""Make playable, shared REC, on-screen messages, Follow state, bank caching and preset-load retries."""
import time
import unittest
from types import SimpleNamespace as Obj
from unittest.mock import patch

from virtual_live import Parameter, Song, Transport, track
from MK3Live.browser import NOT_INDEXED, Places
from MK3Live.connection import Session
from MK3Live.drums import can_make_playable, make_playable


class Slot:
    def __init__(self, clip=None):
        self.clip = clip
        self.has_clip = clip is not None
        self.is_triggered = False
        self.fires = 0

    def fire(self):
        self.fires += 1


def midi_track(name, source="No Input", arm=False):
    return Obj(name=name, has_midi_input=True, can_be_armed=True, arm=arm, is_frozen=False, color=0,
               input_routing_type=Obj(display_name=source),
               input_routing_channel=Obj(display_name="All Channels"),
               available_input_routing_types=[Obj(display_name=n) for n in ("No Input", "MK3 Performance", "IAC Bus 1")],
               available_input_routing_channels=[Obj(display_name="All Channels"), Obj(display_name="Ch. 1")],
               current_monitoring_state=2, devices=[], clip_slots=[Slot(), Slot()],
               mixer_device=Obj(volume=Parameter()))


class LiveSong(Song):
    def __init__(self, tracks, selected):
        self.tracks = tracks
        self.scenes = [object(), object()]
        self.view = Obj(selected_track=selected, selected_scene=self.scenes[0], highlighted_clip_slot=None,
                        follow_song=True)
        self.undo_steps = []
        self.session_record = False

    def begin_undo_step(self):
        self.undo_steps.append("begin")

    def end_undo_step(self):
        self.undo_steps.append("end")


class MakePlayableTests(unittest.TestCase):
    def setUp(self):
        self.drums = midi_track("Drums", "MK3 Performance", arm=True)
        self.hardware = midi_track("Prophet", "IAC Bus 1", arm=True)
        self.synth = midi_track("Synth")
        self.song = LiveSong([self.drums, self.hardware, self.synth], self.synth)

    def test_auto_arm_survives_refused_routing_and_monitor_changes(self):
        class ReadOnlyInput:
            has_midi_input = can_be_armed = True
            arm = False
            is_frozen = False
            name = "Synth"
            available_input_routing_types = [Obj(display_name="MK3 Performance")]
            input_routing_type = property(lambda self: Obj(display_name="No Input"))
            current_monitoring_state = property(lambda self: 2)

        target = ReadOnlyInput()
        self.song.tracks[2] = target
        self.song.view.selected_track = self.drums
        self.assertTrue(Transport().apply(dict(action="track.select", index=2, autoArm=True), self.song))
        self.assertTrue(target.arm)
        self.assertFalse(self.drums.arm)
        self.assertFalse(self.hardware.arm)
        self.assertFalse(make_playable(self.song)[0], "A refused explicit routing request must not report success")
        self.assertEqual(self.song.undo_steps, ["begin", "end"])

    def test_routes_arms_and_only_disarms_other_mk3_tracks(self):
        self.assertTrue(can_make_playable(self.song, self.drums))
        ok, message = make_playable(self.song)
        self.assertTrue(ok)
        self.assertEqual(self.synth.input_routing_type.display_name, "MK3 Performance")
        self.assertEqual(self.synth.current_monitoring_state, 1)
        self.assertTrue(self.synth.arm)
        self.assertFalse(self.drums.arm)
        self.assertTrue(self.hardware.arm, "a track fed by other hardware keeps its arm")
        self.assertEqual(message, "Pads play Synth · disarmed 1 other track")
        self.assertEqual(self.song.undo_steps, ["begin", "end"])
        self.assertFalse(can_make_playable(self.song, self.synth))

    def test_explains_why_a_track_cannot_be_made_playable(self):
        self.song.view.selected_track = Obj(name="Vox", has_midi_input=False, can_be_armed=True, is_frozen=False)
        self.assertEqual(make_playable(self.song), (False, "Select a MIDI track to play"))
        self.song.view.selected_track = self.synth
        self.synth.available_input_routing_types = [Obj(display_name="No Input")]
        ok, message = make_playable(self.song)
        self.assertFalse(ok)
        self.assertIn("MK3 Performance", message)
        self.assertFalse(self.synth.arm)


class RecordTests(unittest.TestCase):
    def setUp(self):
        self.drums = midi_track("Drums", "MK3 Performance", arm=True)
        self.drums.current_monitoring_state = 1
        self.synth = midi_track("Synth")
        self.song = LiveSong([self.drums, self.synth], self.synth)
        self.control = Transport()

    def test_rec_records_on_the_track_the_pads_play(self):
        self.song.view.highlighted_clip_slot = self.synth.clip_slots[0]
        self.assertTrue(self.control.apply(dict(action="transport.record"), self.song))
        self.assertEqual(self.drums.clip_slots[0].fires, 1)
        self.assertEqual(self.synth.clip_slots[0].fires, 0)

    def test_rec_finishes_a_take_then_toggles_overdub(self):
        slot = self.drums.clip_slots[0]
        slot.clip, slot.has_clip = Obj(is_recording=True), True
        self.assertTrue(self.control.apply(dict(action="transport.record"), self.song))
        self.assertEqual(slot.fires, 1)
        slot.clip.is_recording = False
        self.assertTrue(self.control.apply(dict(action="transport.record"), self.song))
        self.assertTrue(self.song.session_record)
        self.assertEqual(self.control.message, "Overdub on")
        self.assertEqual(slot.fires, 1)


class ResultMessageTests(unittest.TestCase):
    def setUp(self):
        self.song = Song()
        self.song.view = Obj(selected_track=track("Drums"), highlighted_clip_slot=None)  # not the shared class view
        self.session = Session("messages")
        self.control = Transport()
        self.control.tick(self.session, self.song)
        self.cid = 0

    def send(self, action, **fields):
        self.cid += 1
        self.session.commands.put((time.monotonic_ns(), dict(fields, id=self.cid, action=action)))
        self.control.tick(self.session, self.song)
        while True:
            reply = self.session.replies.get_nowait()
            if reply["kind"] == "result":
                return reply

    def test_failures_explain_themselves_and_successes_stay_quiet(self):
        reply = self.send("clip.quantize")
        self.assertFalse(reply["ok"])
        self.assertEqual(reply["message"], "Select a MIDI clip to quantize")
        reply = self.send("transport.play")
        self.assertTrue(reply["ok"])
        self.assertNotIn("message", reply)
        reply = self.send("page.soft", index=3, generation=-1)
        self.assertFalse(reply["ok"])
        self.assertNotIn("message", reply, "stale page commands are routine and shouldn't flash the screen")

    def test_unindexed_preset_asks_the_host_to_retry(self):
        library = Obj(iter_children=[])
        self.control.pages.places = Places(lambda: Obj(user_library=library))
        self.song.view.selected_track.has_midi_input = True
        self.song.view.selected_track.is_frozen = False
        reply = self.send("browser.load_file", parts=["Presets", "Pad.adg"])
        self.assertFalse(reply["ok"])
        self.assertEqual(reply["message"], NOT_INDEXED)
        self.assertTrue(reply["retry"])


class StateTests(unittest.TestCase):
    def test_snapshot_reports_follow_and_playability(self):
        drums = midi_track("Drums", "MK3 Performance", arm=True)
        synth = midi_track("Synth")
        song = LiveSong([drums, synth], synth)
        song.is_playing, song.tempo = False, 120.0
        session = Session("state")
        control = Transport()
        control.tick(session, song)
        snapshot = session.replies.get_nowait()
        self.assertTrue(snapshot["follow"])
        self.assertTrue(snapshot["canMakePlayable"])
        self.assertFalse(control.offers_playable("Keys"), "a working route keeps D8 on Device")
        drums.arm = False
        control.route_broken, control.can_make_playable = True, True
        self.assertTrue(control.offers_playable("Keys"))
        self.assertFalse(control.offers_playable("Mixer"))

    def test_device_banks_resolve_once_per_device(self):
        control = Transport()
        device = Obj(name="Drift", class_name="Drift", parameters=[Parameter() for _ in range(9)],
                     can_have_chains=False, visible_macro_count=0)
        with patch("MK3Live.pages.device_banks", return_value=[("Main", [])]) as resolve:
            for _ in range(3):
                control.pages.device_bank_list(device)
            self.assertEqual(resolve.call_count, 1)
            device.parameters.append(Parameter())
            control.pages.device_bank_list(device)
            self.assertEqual(resolve.call_count, 2)
            control.pages.close()
            control.pages.device_bank_list(device)
            self.assertEqual(resolve.call_count, 3)

    def test_disconnect_clears_looper_and_sound_references(self):
        control = Transport()
        control.looper.pending = (Slot(), time.monotonic() + 10)
        control.next_take = time.monotonic() + 1
        control.route_track = midi_track("Drums")
        control.can_make_playable = True
        control.route_broken = True
        control.pages.last_param = (Parameter(), time.monotonic())
        control.pages.sound.last_param = (Parameter(), time.monotonic())
        control.pages.sound.binding = ("Drum",)
        control.disconnect()
        self.assertIsNone(control.looper.pending)
        self.assertEqual(control.next_take, 0.0)
        self.assertIsNone(control.route_track)
        self.assertFalse(control.can_make_playable)
        self.assertFalse(control.route_broken)
        self.assertIsNone(control.pages.last_param)
        self.assertIsNone(control.pages.sound.last_param)
        self.assertIsNone(control.pages.sound.binding)

    def test_double_tap_stop_rewinds_and_new_midi_track_and_pad_mode_memory(self):
        from MK3Live.drums import create_playable_midi_track
        pad = Obj(note=36, name="Kick", chains=[])
        rack = Obj(can_have_drum_pads=True, visible_drum_pads=[pad] * 16, can_have_chains=True, chains=[])
        synth_dev = Obj(name="Pigments", can_have_drum_pads=False, can_have_chains=False)
        drums = midi_track("Drums", "MK3 Performance", arm=True)
        drums.devices = [rack]
        synth = midi_track("Synth", "No Input", arm=False)
        synth.devices = [synth_dev]
        song = LiveSong([drums, synth], drums)
        song.visible_tracks = song.tracks
        song.is_playing = True
        song.loop = True
        song.loop_start = 8.0
        song.current_song_time = 12.0

        control = Transport()
        # First STOP stops playback; second STOP rewinds to loop start; third STOP rewinds to bar 1.
        self.assertTrue(control.apply(dict(action="transport.stop"), song))
        self.assertFalse(song.is_playing)
        self.assertEqual(song.current_song_time, 12.0)
        self.assertTrue(control.apply(dict(action="transport.stop"), song))
        self.assertEqual(song.current_song_time, 8.0)
        self.assertIn("loop start", control.message)
        self.assertTrue(control.apply(dict(action="transport.stop"), song))
        self.assertEqual(song.current_song_time, 0.0)
        self.assertIn("bar 1", control.message)

        # Selecting Synth auto-switches Drum -> Keys and routes No Input -> MK3 Performance + Monitor Auto.
        self.assertTrue(control.apply(dict(action="track.select", index=1, autoArm=True), song))
        self.assertEqual(control.pages.mode, "Keys")
        self.assertEqual(synth.input_routing_type.display_name, "MK3 Performance")
        self.assertEqual(synth.current_monitoring_state, 1)
        # Switch Synth to Chords, bounce back to Drums, then return to Synth -> remembers Chords!
        self.assertTrue(control.apply(dict(action="page.mode", mode="Chords"), song))
        self.assertTrue(control.apply(dict(action="track.select", index=0, autoArm=True), song))
        self.assertEqual(control.pages.mode, "Drum")
        self.assertTrue(control.apply(dict(action="track.select", index=1, autoArm=True), song))
        self.assertEqual(control.pages.mode, "Chords")

        # Appending from the first track preserves the existing Group buttons.
        song.view.selected_track = drums
        def creator(idx):
            created = midi_track("MIDI 3")
            song.tracks.insert(idx if idx >= 0 else len(song.tracks), created)
            return created
        song.create_midi_track = creator
        ok, msg = create_playable_midi_track(song)
        self.assertTrue(ok)
        self.assertIn("C · MIDI 3", msg)
        self.assertEqual(song.tracks[:2], [drums, synth])
        self.assertEqual(song.view.selected_track.name, "MIDI 3")
        self.assertEqual(song.view.selected_track.input_routing_type.display_name, "MK3 Performance")
        self.assertTrue(song.view.selected_track.arm)
        self.assertFalse(synth.arm)


if __name__ == "__main__":
    unittest.main()
