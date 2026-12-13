import unittest
import time
from types import SimpleNamespace
from unittest.mock import patch
from virtual_live import Parameter, Song, Transport, track
from MK3Live.connection import Session


class VolumeTests(unittest.TestCase):
    def setUp(self):
        self.song = Song()
        self.song.view.selected_track = track("Drums")
        self.control = Transport()
        self.session = Session("fake")
        self.tick()
        self.cid = 0

    def tick(self):
        self.control.tick(self.session, self.song)

    def command(self, action, cid=None, **fields):
        if cid is None:
            self.cid += 1
            cid = self.cid
        command = dict(id=cid, generation=self.control.generation, target="volume", gesture="touch")
        command.update(fields)
        self.session.commands.put((time.monotonic_ns(), dict(command, action=action)))
        self.tick()

    def test_duplicate_command_replays_its_message_without_running_again(self):
        self.session.replies.get_nowait()
        self.command("page.nudge", punch=True)
        first = self.session.replies.get_nowait()
        self.assertIn("Start recording", first["message"])
        with patch.object(self.control, "execute", side_effect=AssertionError("command was repeated")):
            self.command("page.nudge", cid=1, punch=True)
        reply = self.session.replies.get_nowait()
        while reply["kind"] != "result":
            reply = self.session.replies.get_nowait()
        self.assertEqual(reply["message"], first["message"])
        self.assertFalse(reply["ok"])

    def test_listener_refresh_rebind_and_idle_work(self):
        calls = []
        def observable(obj, key):
            callbacks = []
            setattr(obj, "add_" + key + "_listener", callbacks.append)
            setattr(obj, "remove_" + key + "_listener", callbacks.remove)
            return callbacks

        view = self.song.view
        selected = observable(view, "selected_track")
        old = view.selected_track.mixer_device.volume
        values = observable(old, "value")
        original = old.str_for_value
        old.str_for_value = lambda value: calls.append(value) or original(value)
        self.session = Session("listeners", incremental=True)
        self.tick()
        self.assertEqual(len(selected), 1)
        self.assertEqual(len(values), 1)
        self.session.replies.get_nowait()
        old.value = 0.6
        values[0]()
        self.control.next_state = float("inf")
        self.tick()
        self.assertEqual(self.session.replies.get_nowait()["changes"]["volume"], "0.6000")
        self.control.next_state = 0
        self.tick()
        self.assertTrue(self.session.replies.empty())
        self.assertEqual(calls, [0.5, 0.6])
        view.selected_track = track("Next")
        selected[0]()
        self.tick()
        self.assertEqual(values, [])
        self.assertEqual(len(selected), 1)
        self.control.disconnect()
        self.assertEqual(selected, [])

    def test_delta_resync_and_latest_meter(self):
        self.session = Session("incremental", incremental=True)
        self.tick()
        full = self.session.replies.get_nowait()
        self.assertEqual(full["kind"], "snapshot")
        self.command("transport.play")
        self.session.replies.get_nowait()  # ordered acknowledgement
        update = self.session.replies.get_nowait()
        self.assertEqual(update["base"], full["revision"])
        # Starting transport re-anchors the song clock Note Repeat syncs to, and the PATTERN view's playhead.
        self.assertEqual(set(update["changes"]), {"playing", "clock", "looper"})
        self.assertTrue(update["changes"]["looper"]["playing"])
        self.assertTrue(update["changes"]["clock"]["running"])
        self.session.resync.set()
        self.control.next_state = 0
        self.tick()
        self.assertTrue(self.session.replies.get_nowait()["playing"])
        self.session.put_meter(1, [0])
        self.session.put_meter(2, [7])
        self.assertEqual(self.session.take_meter()["levels"], [7])
        self.assertIsNone(self.session.take_meter())

    def test_keys_route_changes_without_rack_scans_or_note_rebinding(self):
        keys, other = track("Keys"), track("Bass")
        self.song.view = SimpleNamespace(selected_track=keys)
        self.song.tracks = [keys, other]
        for item in self.song.tracks:
            item.has_midi_input = item.can_be_armed = True
            item.arm = True
            item.current_monitoring_state = 1
            item.input_routing_type = SimpleNamespace(display_name="MK3 Performance")
            item.input_routing_channel = SimpleNamespace(display_name="Ch. 1")
        callbacks = {}
        for prop in ("arm", "current_monitoring_state", "input_routing_type", "input_routing_channel", "name"):
            listeners = callbacks[prop] = []
            setattr(other, "add_" + prop + "_listener", listeners.append)
            setattr(other, "remove_" + prop + "_listener", listeners.remove)
        with patch.object(self.control.drum_controls, "snapshot", side_effect=AssertionError("Rack scan in Keys")):
            self.command("page.mode", mode="Keys")
            page = self.control.previous["page"]
            self.assertEqual(page["routingNotice"], "2 armed MK3 tracks")
            self.control.reconcile_at = float("inf")
            def edit(prop, value, notice):
                setattr(other, prop, value)
                callbacks[prop][0]()
                self.control.next_state = float("inf")
                self.tick()
                self.assertEqual(self.control.previous["page"], dict(page, routingNotice=notice))
            edit("arm", False, "")
            edit("current_monitoring_state", 0, "Monitor In: Bass")
            edit("input_routing_channel", SimpleNamespace(display_name="Ch. 2"), "")
            edit("input_routing_channel", SimpleNamespace(display_name="Ch. 1"), "Monitor In: Bass")
            edit("name", "Synth", "Monitor In: Synth")
            edit("input_routing_type", SimpleNamespace(display_name="Other"), "")
        self.control.disconnect()
        self.assertTrue(all(not listeners for listeners in callbacks.values()))

    def test_deleted_cached_parameter_cannot_interrupt_volume_snapshot(self):
        class RevocableParameter(Parameter):
            valid = True

            def __eq__(self, other):
                if not self.valid:
                    raise RuntimeError("Live object is no longer valid")
                return self is other

        stale = RevocableParameter()
        self.control.pages.format_value(stale)
        stale.valid = False
        volume = self.song.view.selected_track.mixer_device.volume
        volume.value = 0.75
        self.control.listeners.changed()
        self.tick()
        self.assertEqual(self.control.previous["volume"], "0.7500")
        self.assertFalse(any(entry[0] is stale for entry in self.control.pages.formatted))
        with patch.object(volume, "str_for_value", side_effect=AssertionError("lost cache hit")):
            self.assertEqual(self.control.pages.format_value(volume), "0.7500")

    def test_rebase_retry_switch_and_timeout(self):
        old = self.song.view.selected_track.mixer_device.volume
        self.command("gesture.begin")
        self.assertTrue(old.touched)
        old.value = 0.7
        self.command("parameter.nudge", delta=3)
        self.command("parameter.nudge", cid=self.cid, delta=3)
        self.assertAlmostEqual(old.value, 0.7 + 3 / 127)
        generation = self.control.generation
        self.song.view.selected_track = track("Synth")
        self.command("parameter.nudge", generation=generation, delta=-4)
        self.assertFalse(old.touched)
        new = self.song.view.selected_track.mixer_device.volume
        self.assertEqual(new.value, 0.5)
        self.command("gesture.begin")
        with patch("MK3Live.parameters.time") as clock:
            clock.monotonic.return_value = time.monotonic() + 1
            self.tick()
        self.assertFalse(new.touched)
        self.command("gesture.begin")
        self.session.closed.set()
        self.tick()
        self.assertFalse(new.touched)

    def test_replacing_drum_rack_with_synth_survives_boost_argument_error(self):
        class BoostArgumentError(TypeError):
            pass

        class RevocableRack:
            can_have_drum_pads = True
            can_have_chains = False
            valid = True

            def __init__(self):
                self.listeners = []
                self.visible_drum_pads = [
                    SimpleNamespace(note=n, name=str(n), mute=False, solo=False, chains=[SimpleNamespace(color=12)])
                    for n in range(36, 52)
                ]
                self.view = SimpleNamespace(selected_drum_pad=None)

            def add_visible_drum_pads_listener(self, cb):
                self.listeners.append(cb)

            def remove_visible_drum_pads_listener(self, cb):
                if not self.valid:
                    raise BoostArgumentError("RackDevice.remove_visible_drum_pads_listener did not match C++ signature")
                self.listeners.remove(cb)

            def __eq__(self, other):
                if not self.valid:
                    raise BoostArgumentError("Invalidated RackDevice handle")
                return self is other

        rack = RevocableRack()
        device_listeners = []
        drums = track("Drums")
        drums.has_midi_input = drums.can_be_armed = drums.arm = True
        drums.current_monitoring_state = 1
        drums.input_routing_type = SimpleNamespace(display_name="MK3 Performance")
        drums.input_routing_channel = SimpleNamespace(display_name="All Channels")
        drums.devices = [rack]
        drums.color = 0
        drums.clip_slots = [SimpleNamespace(has_clip=False, is_triggered=False)]
        drums.is_frozen = False
        drums.add_devices_listener = device_listeners.append
        drums.remove_devices_listener = device_listeners.remove

        self.song.scenes = [object()]
        self.song.tracks = [drums]
        self.song.view = SimpleNamespace(selected_track=drums, selected_scene=self.song.scenes[0])

        self.session = Session("rack-swap", incremental=True)
        self.tick()
        self.assertEqual(len(self.control.previous["drums"]["pads"]), 16)
        self.assertEqual(len(rack.listeners), 1)
        self.assertEqual(len(device_listeners), 1)

        # Replace Drum Rack with a synth (e.g. Pigments): Live invalidates the old RackDevice handle.
        rack.valid = False
        pigments = SimpleNamespace(name="Pigments", can_have_drum_pads=False, can_have_chains=False, parameters=[])
        drums.devices = [pigments]
        device_listeners[0]()
        self.control.next_state = 0
        self.tick()

        self.assertFalse(self.session.closed.is_set())
        self.assertEqual(self.control.previous["drums"]["pads"], [])
        self.assertIn("no visible Drum Rack", self.control.previous["drums"]["status"])
        # Subsequent ticks and disconnect must remain healthy without leaking stale subscriptions.
        self.control.next_state = 0
        self.tick()
        self.control.disconnect()
        self.assertEqual(self.control.listeners.subscriptions, [])

    def test_command_exception_is_logged_once(self):
        logs = []
        tr = Transport(log=logs.append)
        sess = Session("err")
        tr.tick(sess, self.song)

        def boom(cmd, song):
            raise RuntimeError("boom")

        tr.last_result.message = "Old message"
        tr.last_result.retry = True
        tr.execute = boom
        sess.commands.put((time.monotonic_ns(), dict(id=1, action="page.soft", index=7)))
        sess.commands.put((time.monotonic_ns(), dict(id=2, action="page.soft", index=7)))
        tr.tick(sess, self.song)
        self.assertEqual(len(logs), 1)
        self.assertIn("page.soft", logs[0])
        self.assertIn("RuntimeError: boom", logs[0])
        self.assertIsNone(tr.message)
        self.assertFalse(tr.retry)


class FeedbackTests(unittest.TestCase):
    def setUp(self):
        from virtual_live import FakeSong, FakeTrack
        self.song = FakeSong(FakeTrack("A"), FakeTrack("B"))
        self.song.root_note = 0
        self.song.scale_mode = True
        self.song.scale_name = "Major"
        self.control = Transport()
        self.session = Session("test", incremental=True)
        self.tick()
        self.cid = 0

    def tick(self):
        self.control.tick(self.session, self.song)
        messages = []
        while not self.session.replies.empty():
            messages.append(self.session.replies.get_nowait())
        return messages

    def select(self, mode):
        self.cid += 1
        self.session.commands.put((time.monotonic_ns(), dict(id=self.cid, action="page.mode", mode=mode)))
        result, delta = self.tick()
        self.assertTrue(result["ok"])
        self.assertEqual(delta["changes"]["page"]["mode"], mode)

    def test_selection_timestamp_survives_take_snapshot_and_expires_on_publish(self):
        self.song.view.selected_track = self.song.tracks[1]
        observed = time.monotonic_ns()
        self.control.listeners.selection_ns = observed
        self.control.listeners.structure()
        delta = self.tick()[0]
        self.assertEqual(delta["start"], observed)
        self.assertGreaterEqual(delta["ns"], observed)
        self.assertIsNone(self.control.listeners.selection_ns)

    def test_routing_reused_on_selection_and_released_on_replacement_and_disconnect(self):
        from virtual_live import FakeTrack
        a, b = self.song.tracks
        a.can_be_armed = b.can_be_armed = True
        self.select("Drum")
        callback = a._listeners["input_routing_type"][0]
        self.cid += 1
        self.session.commands.put((time.monotonic_ns(), dict(id=self.cid, action="track.select", index=1)))
        self.assertTrue(self.tick()[0]["ok"])
        self.assertIs(self.song.view.selected_track, b)
        self.assertIs(a._listeners["input_routing_type"][0], callback)
        self.assertEqual(a.listener_count("input_routing_type"), 1)
        other = FakeTrack("Replacement")
        other.can_be_armed = True
        self.song.tracks[0] = other
        self.song.fire("tracks")
        self.tick()
        self.assertEqual(a.listener_count("input_routing_type"), 0)
        self.assertEqual(other.listener_count("input_routing_type"), 1)
        self.select("Keys")
        other.fire("input_routing_type")
        self.assertTrue(self.control.listeners.routing_dirty)
        self.assertEqual(other.listener_count("devices"), 0)
        self.control.disconnect()
        self.assertEqual(other.listener_count("input_routing_type"), 0)
        self.assertEqual(self.control.listeners.routing_tracks, ())

    def test_benchmark_rejects_an_armed_fixture(self):
        from virtual_live import FakeSong, FakeTrack
        self.song = FakeSong(*(FakeTrack("MK3 Probe %d" % i) for i in range(8)))
        self.song.tracks[7].can_be_armed = self.song.tracks[7].arm = True
        self.session.commands.put((time.monotonic_ns(), dict(id=1, action="track.select", index=1, benchmark=1)))
        self.assertFalse(self.tick()[0]["ok"])
        self.assertIs(self.song.view.selected_track, self.song.tracks[0])

    def test_benchmark_cannot_select_tracks_in_a_normal_set(self):
        initial = self.song.view.selected_track
        self.session.commands.put((time.monotonic_ns(), dict(id=1, action="track.select", index=1, benchmark=1)))
        result = self.tick()[0]
        self.assertFalse(result["ok"])
        self.assertIs(initial, self.song.view.selected_track)

    def test_same_page_ack_and_group_feedback(self):
        self.select("Drum")
        other = self.song.tracks[1]
        other.mute = True
        other.fire("mute")
        self.assertTrue(self.tick()[0]["changes"]["tracks"][1]["mute"])

    def test_scale_follows_pad_mode_under_device(self):
        self.select("Keys")
        self.select("Device")
        self.song.root_note = 2
        self.song.fire("root_note")
        self.assertIn("padNotes", self.tick()[0]["changes"])
        self.control.disconnect()
        self.assertEqual(self.song.listener_count("root_note"), 0)
