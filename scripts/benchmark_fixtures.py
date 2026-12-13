"""In-process Remote Script benchmarks. Fixture setup and assertions are untimed."""
import json
import math
from pathlib import Path
import sys
import time
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "Tests"))
from virtual_live import FakeDevice, FakeSong, FakeTrack, Observable, PluginParameter, Transport
from test_clip_view_and_arrange import Clip, note
from MK3Live.connection import Session, encode_line


class MidiClip(Clip, Observable):
    reads = 0

    def get_notes_extended(self, *args):
        self.reads += 1
        return super().get_notes_extended(*args)


def fixture(size, notes, parameters=8):
    song = FakeSong(*(FakeTrack(str(i)) for i in range(size)))
    song.scenes = [SimpleNamespace(name="Scene 1")]
    song.view.selected_scene = song.scenes[0]
    song.signature_numerator = song.signature_denominator = 4
    song.current_song_time = song.loop_start = 0.
    song.loop_length = 8.
    song.loop = song.record_mode = song.session_record = song.arrangement_overdub = False
    song.root_note, song.scale_mode, song.scale_name = 0, True, "Major"
    for track in song.tracks:
        track.can_be_armed = track.has_audio_output = True
        track.current_monitoring_state = 1
        track.input_routing_type = SimpleNamespace(display_name="MK3 Performance")
        track.input_routing_channel = SimpleNamespace(display_name="All Channels")
        track.clip_slots = [SimpleNamespace(has_clip=False, is_triggered=False, canonical_parent=track)]
    target = song.tracks[0]
    target.arm = True
    device = FakeDevice("Synth", [PluginParameter("Device On")] + [PluginParameter(f"P{i}") for i in range(parameters)])
    target.devices = [device]
    target.view.selected_device = device
    device.canonical_parent = target
    clip = MidiClip([note(60 + i % 12, 4 + 8. * i / notes) for i in range(notes)])
    slot = target.clip_slots[0]
    slot.has_clip, slot.clip = True, clip
    clip.canonical_parent = slot
    song.view.highlighted_clip_slot = slot
    return song, clip


def connect(song, mode="Drum", pads="Drum"):
    control, session = Transport(log=print), Session("probe", incremental=True)
    control.tick(session, song)
    session.replies.get_nowait()
    for page in (pads, mode):
        assert control.pages.apply(dict(action="page.mode", mode=page), song)
    control.listeners.structure()
    session.resync.set()
    control.tick(session, song)
    assert (control.pages.mode, control.pages.pad_mode) == (mode, pads)
    first = session.replies.get_nowait()
    assert first["kind"] == "snapshot" and "unavailable" not in first["page"].get("title", "")
    control.reconcile_at = math.inf  # Timed separately, independent of the machine speed.
    return control, session, first


def drain(session):
    while not session.replies.empty():
        yield session.replies.get_nowait()


def replay(notes, event, size, count, parameters=8):
    song, clip = fixture(size, notes, parameters)
    control, session, first = connect(song)
    assert len(first["clipView"]["notes"]) == min(256, notes)
    assert len(first["sound"]["rows"]) == 8
    volume = song.tracks[0].mixer_device.volume
    samples = []
    for i in range(count + 10):
        if event == "volume":
            volume.value = .4 + .2 * (i % 2)
            volume.fire("value")
        else:
            command = dict(id=i+1, action=event, gesture="", generation=first["sound"]["generation"],
                           index=0, delta=1 if i % 2 else -1)
            session.commands.put_nowait((time.monotonic_ns(), command))
        start = time.perf_counter_ns()
        control.tick(session, song)
        elapsed = time.perf_counter_ns() - start
        replies = list(drain(session))
        if event != "volume":
            assert any(m["kind"] == "result" and m["ok"] and m["id"] == i+1 for m in replies), replies
        field = "volume" if event == "volume" else "sound"
        assert any(field in m.get("changes", {}) for m in replies), replies
        if i == 9:
            clip.reads = 0
        if i >= 10:
            samples.append(elapsed)
    assert clip.reads == 0, "unexpected repeated note reads"
    return samples


def state_ticks(event, count, size=64):
    """Force the same timer deadlines on every run, including separate reconciliation trials."""
    song, _ = fixture(size, 2048)
    track = song.tracks[0]
    if event in ("pigments", "synth"):
        from virtual_live import pigments_device
        from test_native_synths import FakeSynth
        device = pigments_device() if event == "pigments" else FakeSynth()
        track.devices = [device]
        track.view.selected_device = device
        device.canonical_parent = track
        mode = "Device"
    else:
        mode = event if event in ("Keys", "Chords", "Arrange", "Step", "Mixer") else "Drum"
    control, session, first = connect(song, mode, mode if mode in ("Keys", "Chords", "Step") else "Drum")
    if mode == "Device":
        assert first[event]
    samples = []
    for i in range(count + 10):
        control.next_state = 0
        target = 1 - i % 2
        if event == "select":
            session.commands.put_nowait((time.monotonic_ns(), dict(id=i+1, action="track.select", index=target)))
        elif mode == "Mixer":
            track.output_meter_level = target
        elif event != "idle":
            control.reconcile_at = 0
            track.mixer_device.volume.value = .4 + .2 * target
        start = time.perf_counter_ns()
        control.tick(session, song)
        elapsed = time.perf_counter_ns() - start
        messages = list(drain(session))
        if event == "select":
            assert messages[0]["ok"] and messages[0]["id"] == i+1
            assert messages[-1]["changes"]["selected"] == str(target)
        elif mode == "Mixer":
            assert session.take_meter()["levels"][0] == 8 * target
        elif event == "idle":
            assert not messages and not session.closed.is_set()
        else:
            assert "volume" in messages[-1]["changes"] and control.previous["page"]["mode"] == mode
            if mode == "Device":
                assert control.previous[event]
        if i >= 10:
            samples.append(elapsed)
    return samples


def wire_samples(count):
    song, _ = fixture(256, 2048)
    control, session, snapshot = connect(song)
    assert len(snapshot["clipView"]["notes"]) == 256
    volume = song.tracks[0].mixer_device.volume
    volume.value = .7
    volume.fire("value")
    control.tick(session, song)
    delta = session.replies.get_nowait()
    assert "volume" in delta["changes"]
    results = {}
    for message in (snapshot, delta):
        samples = []
        expected = json.loads(encode_line(message))
        for i in range(count + 10):
            start = time.perf_counter_ns()
            decoded = json.loads(encode_line(message))
            elapsed = time.perf_counter_ns() - start
            assert decoded == expected
            if i >= 10:
                samples.append(elapsed)
        results["wire." + message["kind"]] = samples
    return results


def interactions(event, count):
    """Benchmark whole interactions including their state updates, with exact result checks."""
    song, clip = fixture(32, 256)
    song.continue_playing = lambda: setattr(song, "is_playing", True)
    song.stop_playing = lambda: setattr(song, "is_playing", False)
    slot = song.tracks[0].clip_slots[0]
    slot.is_group_slot = False
    slot.set_fire_button_state = lambda down: setattr(slot, "is_triggered", down)
    control, session, initial = connect(song, "Session", "Session") if event == "launch" else connect(song)
    generation = initial["page"]["generation"]
    volume = song.tracks[0].mixer_device.volume
    samples, cid = [], 0
    for i in range(count + 10):
        odd = bool(i % 2)
        if event == "gesture":
            target = dict(target="volume", generation=control.generation, gesture="turn")
            commands = [dict(target, action="gesture.begin")]
            commands.extend(dict(target, action="parameter.nudge", delta=d) for d in (1, 1, -1, -1))
            commands.append(dict(target, action="gesture.end"))
        elif event == "launch":
            commands = [dict(action="page.padUp" if odd else "page.padDown", index=0, generation=generation)]
        elif event == "transport":
            commands = [dict(action="transport.stop" if odd else "transport.play")]
        elif event == "page":
            commands = [dict(action="page.mode", mode="Drum" if odd else "Device")]
        else:
            commands = [dict(action="track." + event, index=1)]
        for command in commands:
            cid += 1
            session.commands.put_nowait((time.monotonic_ns(), dict(command, id=cid)))
        start = time.perf_counter_ns()
        control.tick(session, song)
        while not session.commands.empty() and not session.closed.is_set():
            control.tick(session, song)
        elapsed = time.perf_counter_ns() - start
        replies = list(drain(session))
        ids = [r["id"] for r in replies if r["kind"] == "result" and r["ok"]]
        assert ids == list(range(cid - len(commands) + 1, cid + 1)), (event, ids)
        if event == "gesture":
            assert not volume.touched and abs(volume.value - .5) < 1e-6
        elif event == "launch":
            assert control.previous["page"]["lights"][0] == ("clip" if odd else "queued")
        elif event == "transport":
            assert control.previous["playing"] != odd
        elif event == "page":
            assert control.previous["page"]["mode"] == commands[0]["mode"]
        else:
            assert control.previous["tracks"][1][event] != odd
        if i >= 10:
            samples.append(elapsed)
    return samples


def python_samples(count):
    samples = {}
    for size in (8, 32, 64, 128, 256):
        for notes in (256, 2048):
            for event in ("volume", "sound.nudge"):
                samples[f"{event}.{size}t.{notes}"] = replay(notes, event, size, count)
    samples.update(wire_samples(count))
    for size in (64, 128, 256):
        samples[f"select.{size}t.2048"] = state_ticks("select", count, size)
    for event in ("idle", "Mixer", "Arrange", "Step", "Keys", "Chords", "pigments", "synth"):
        samples["tick." + event] = state_ticks(event, count)
    samples["sound.512parameters"] = replay(2048, "sound.nudge", 64, count, parameters=512)
    for event in ("gesture", "transport", "page", "launch", "mute", "solo"):
        samples[event] = interactions(event, count)
    return samples
