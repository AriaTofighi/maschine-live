import json
import unittest
from types import SimpleNamespace as Obj
from unittest.mock import patch

from virtual_live import Parameter, Transport
from MK3Live.clip_view import ClipViewReader, PlayheadAnchor
from MK3Live.connection import Session
from MK3Live.listeners import StateListeners
from MK3Live.pages import Pages


def note(pitch, start, duration=.25, velocity=100, mute=False):
    return Obj(pitch=pitch, start_time=start, duration=duration, velocity=velocity, mute=mute)


class Clip:
    is_midi_clip = True
    is_arrangement_clip = False
    is_playing = False
    is_recording = False
    is_overdubbing = False
    looping = True
    loop_start = 4.
    loop_end = 12.
    length = 12.
    playing_position = 5.5
    color = 0xFF4422

    def __init__(self, notes=(), *, name="MIDI", start=0., end=1.):
        self.notes = notes
        self.name, self.start_time, self.end_time = name, start, end

    def get_notes_extended(self, pitch, pitch_span, start, span):
        return [n for n in self.notes if pitch <= n.pitch < pitch+pitch_span and start <= n.start_time < start+span]


def track(name="MIDI", **fields):
    defaults = dict(name=name, color=0xFF8844, arm=True, mute=False, solo=False, has_midi_input=True,
                    can_be_armed=True, is_frozen=False, devices=[], arrangement_clips=[], clip_slots=[],
                    mixer_device=Obj(volume=Parameter()))
    return Obj(**dict(defaults, **fields))


def song(*tracks):
    scene = object()
    view = Obj(selected_track=tracks[0], selected_scene=scene, detail_clip=None,
               highlighted_clip_slot=None, follow_song=False)
    return Obj(view=view, scenes=[scene], is_playing=False, tempo=120., current_song_time=0.,
               signature_numerator=4, signature_denominator=4, loop=False, loop_start=0.,
               loop_length=8., record_mode=False, session_record=False, arrangement_overdub=False,
               visible_tracks=list(tracks), tracks=list(tracks))


def observe(obj, prop):
    callbacks = []
    setattr(obj, "add_" + prop + "_listener", callbacks.append)
    setattr(obj, "remove_" + prop + "_listener", callbacks.remove)
    return callbacks


class ClipViewTests(unittest.TestCase):
    def setUp(self):
        self.track = track()
        self.song = song(self.track)
        self.pages = Pages()
        self.pages.mode = self.pages.pad_mode = "Keys"
        self.pages.route_track = self.track
        self.reader = ClipViewReader()

    def add_session_clip(self, clip):
        slot = Obj(has_clip=True, clip=clip, canonical_parent=self.track)
        clip.canonical_parent = slot
        self.track.clip_slots.append(slot)
        return slot

    def test_melodic_range_clip_coordinates_and_playback(self):
        clip = Clip([note(64, 3.5), note(67, 4.25, .33333, mute=True), note(69, 11.), note(71, 12.)])
        self.song.view.highlighted_clip_slot = self.add_session_clip(clip)
        self.song.is_playing = clip.is_playing = True
        state = self.reader.snapshot(self.song, self.pages)
        self.assertEqual(state["notes"], [[67, .25, .333, 100, 1], [69, 7., .25, 100, 0]])
        self.assertFalse(state["isDrum"])
        self.assertEqual(state["lanes"], [])
        self.assertEqual(state["maxPitch"]-state["minPitch"], 14)
        self.assertLessEqual(state["minPitch"], 65)
        self.assertGreaterEqual(state["maxPitch"], 71)
        self.assertEqual(state["beat"], 1.5)
        clip.is_playing = False
        self.assertEqual(self.reader.snapshot(self.song, self.pages)["beat"], 0.)

    def test_empty_clip_frames_playable_notes_and_high_pitch_boundary(self):
        clip = Clip()
        self.song.view.highlighted_clip_slot = self.add_session_clip(clip)
        self.pages.keys.octave = 10
        state = self.reader.snapshot(self.song, self.pages)
        self.assertEqual(state["notes"], [])
        self.assertEqual((state["minPitch"], state["maxPitch"]), (113, 127))
        self.assertTrue(all(state["minPitch"] <= p <= state["maxPitch"]
                            for p in self.pages.keys.compute(self.song)[2] if p >= 0))

    def test_drum_lanes_prioritize_the_focused_pad_and_clip_pitches(self):
        pads = [Obj(note=p, name="Very long pad name", chains=[Obj(color=p)]) for p in range(32, 53)]
        rack = Obj(can_have_drum_pads=True, visible_drum_pads=pads[:16], drum_pads=pads,
                  view=Obj(selected_drum_pad=pads[-1]))
        self.track.devices = [rack]
        self.song.view.highlighted_clip_slot = self.add_session_clip(Clip([note(30, 4.), note(51, 4.)]))
        lanes = self.reader.snapshot(self.song, self.pages)["lanes"]
        self.assertEqual(len(lanes), 16)
        pitches = [lane["pitch"] for lane in lanes]
        self.assertEqual(pitches, sorted(pitches))
        self.assertTrue({30, 51, 52}.issubset(pitches))
        self.assertEqual(lanes[-1], dict(pitch=52, name="Very long pa", color=52))

    def test_recording_takes_precede_the_selected_clip_and_get_an_initial_grid(self):
        selected = self.add_session_clip(Clip(name="Selected"))
        clip = Clip(name="Take")
        clip.looping, clip.length, clip.playing_position = False, 0., 1.25
        self.add_session_clip(clip)
        self.song.view.highlighted_clip_slot = selected
        self.track.playing_slot_index = 1
        self.song.session_record = self.song.is_playing = clip.is_playing = clip.is_recording = True
        state = self.reader.snapshot(self.song, self.pages, bars=4)
        self.assertEqual((state["name"], state["loopEnd"], state["beat"]), ("Take", 16., 1.25))
        self.assertTrue(state["recording"])
        self.assertFalse(state["overdub"])
        clip.is_recording = False
        clip.is_overdubbing, clip.length = True, 8.
        state = self.reader.snapshot(self.song, self.pages)
        self.assertTrue(state["overdub"])
        clip.is_overdubbing = False
        state = self.reader.snapshot(self.song, self.pages)
        self.assertEqual(state["name"], "Selected")
        self.assertFalse(state["overdub"])

    def test_arrangement_record_ready_and_active_clip(self):
        self.pages.mode = "Arrange"
        self.pages.arranger = True
        self.song.loop, self.song.loop_start, self.song.loop_length = True, 32., 16.
        self.song.record_mode, self.song.current_song_time = True, 37.25
        stopped = self.reader.snapshot(self.song, self.pages)
        self.assertFalse(stopped["recording"])
        self.song.is_playing = True
        state = self.reader.snapshot(self.song, self.pages)
        self.assertEqual((state["notes"], state["loopEnd"], state["beat"]), ([], 16., 5.25))
        self.assertTrue(state["recording"])
        clip = Clip([note(56, 4.)], name="New take", start=32., end=40.)
        clip.is_arrangement_clip = clip.is_recording = True
        clip.canonical_parent = self.track
        self.track.arrangement_clips.append(clip)
        self.song.view.detail_clip = Clip(name="Other")
        self.assertEqual(self.reader.snapshot(self.song, self.pages)["name"], "New take")
        self.pages.arrange.wide = True
        self.assertIsNone(self.reader.snapshot(self.song, self.pages))

    def test_arrange_preview_uses_song_time_for_an_unnamed_stopped_clip(self):
        self.pages.mode, self.pages.arranger = "Arrange", True
        clip = Clip(name="  ", start=8., end=24.)
        clip.is_arrangement_clip, clip.start_marker = True, 6.
        self.track.arrangement_clips = [clip]
        self.song.view.detail_clip = clip
        self.song.is_playing = True
        for position, active, beat in [(7., False, 0.), (8., True, 2.), (9.5, True, 3.5),
                                       (14., True, 0.), (23., True, 1.), (24., False, 0.)]:
            self.song.current_song_time = position
            view = self.reader.snapshot(self.song, self.pages)
            self.assertEqual((view["name"], view["arrangementOffset"]), ("MIDI Clip", 2.))
            self.assertEqual((view["playing"], view["beat"]), (active, beat))
        self.assertEqual(self.pages.snapshot(self.song)["arrange"]["targetLabel"], "MIDI Clip · bars 3–6")
        self.song.current_song_time = 10.
        self.track.back_to_arranger = True
        view = self.reader.snapshot(self.song, self.pages)
        self.assertNotIn("arrangementOffset", view)
        self.assertFalse(view["playing"])

    def test_arrange_preview_aligns_trimmed_notes_and_unwarped_audio(self):
        self.pages.mode, self.pages.arranger = "Arrange", True
        clip = Clip([note(60, 1.), note(61, 10.)], name="Lead", start=16., end=24.)
        clip.is_arrangement_clip, clip.looping = True, False
        clip.start_marker, clip.length = 8., 8.
        self.track.arrangement_clips = [clip]
        self.song.is_playing, self.song.current_song_time = True, 18.
        view = self.reader.snapshot(self.song, self.pages)
        self.assertEqual((view["name"], view["beat"], view["loopStart"]), ("Lead", 2., 8.))
        self.assertEqual(view["notes"], [[61, 2., .25, 100, 0]])
        clip.is_midi_clip, clip.name, clip.length = False, "", 4.
        view = self.reader.snapshot(self.song, self.pages)
        self.assertEqual((view["name"], view["loopEnd"], view["beat"]), ("Audio Clip", 8., 2.))

    def test_listener_changes_and_structural_rebind(self):
        clip = Clip()
        slot = self.add_session_clip(clip)
        notes = observe(clip, "notes")
        recording = observe(clip, "is_overdubbing")
        has_clip = observe(slot, "has_clip")
        highlighted = self.song.view.highlighted_clip_slot = Obj(has_clip=False)
        new_clip = observe(highlighted, "has_clip")
        listeners = StateListeners()
        listeners.bind(self.song, self.pages, Obj(binding=None))
        listeners.dirty = False
        notes[0]()
        self.assertTrue(listeners.dirty)
        listeners.dirty = False
        recording[0]()
        self.assertTrue(listeners.dirty)
        new_clip[0]()
        self.assertTrue(listeners.rebind)
        listeners.clear()
        self.assertFalse(notes or recording or has_clip or new_clip)

    def test_anchor_throttles_unrelated_snapshots_within_250ms(self):
        anchor = PlayheadAnchor()
        with patch("MK3Live.clip_view.time.monotonic_ns", side_effect=[0, 100_000_000, 150_000_000, 250_000_000, 251_000_000]):
            first = anchor.read("clip", 1., True, 120.)
            self.assertEqual(anchor.read("clip", 1.2, True, 120.), first)
            # A scrub / jump within the throttle window re-anchors immediately instead of waiting 250ms.
            jumped = anchor.read("clip", 8.0, True, 120.)
            self.assertEqual((jumped["beat"], jumped["anchorNs"]), (8.0, 150_000_000))
            # A smooth loop wrap stays throttled.
            loop_anchor = PlayheadAnchor()
            with patch("MK3Live.clip_view.time.monotonic_ns", side_effect=[0, 100_000_000]):
                start = loop_anchor.read("loop", 3.9, True, 120., wrap=4.0)
                self.assertEqual(loop_anchor.read("loop", 0.1, True, 120., wrap=4.0), start)
            self.assertEqual(anchor.read("clip", 8.2, True, 120.), jumped)
            self.assertEqual(anchor.read("clip", 8.51, False, 120.)["beat"], 8.51)


class ArrangePageTests(unittest.TestCase):
    def setUp(self):
        self.tracks = [track(str(i)) for i in range(10)]
        self.song = song(*self.tracks)
        self.pages = Pages()
        self.pages.mode = "Arrange"
        self.page = self.pages.arrange

    def command(self, action, **fields):
        return self.page.apply(self.pages, self.song, dict(action=action, generation=self.pages.generation, **fields))

    def snapshot(self):
        return self.page.snapshot(self.pages, self.song)["arrange"]

    def test_distant_selection_reveals_target_and_manual_scroll_stays_put(self):
        first = Clip(name="Verse", start=0, end=4)
        last = Clip(name="Outro", start=128, end=132)
        self.tracks[0].arrangement_clips = [first, last]
        for target, expected in ((first, 0), (last, 128), (first, 0)):
            self.song.view.detail_clip = target
            state = self.snapshot()
            self.assertEqual(state["viewStart"], expected)
            highlighted = [clip[2] for clip in state["tracks"][0]["clips"] if clip[-1]]
            self.assertEqual(highlighted, [target.name])
            self.assertIn(target.name, state["targetLabel"])
        self.command("page.axis", axis="horizontal", delta=1)
        self.assertEqual(self.snapshot()["viewStart"], 4)
        self.command("page.axis", axis="horizontal", tilt=True, delta=1)
        self.assertIs(self.song.view.detail_clip, last)
        self.assertEqual(self.snapshot()["viewStart"], 128)

    def test_track_windows_toggles_and_auto_follow(self):
        self.assertEqual(len(self.snapshot()["tracks"]), 4)
        self.command("page.soft", index=5)
        self.assertEqual(len(self.snapshot()["tracks"]), 6)
        self.command("page.axis", axis="vertical", delta=7)
        state = self.snapshot()
        self.assertEqual((state["trackOffset"], state["tracks"][-1]["name"]), (2, "7"))
        self.song.view.selected_track = self.tracks[-1]
        self.assertEqual(self.snapshot()["trackOffset"], 4)
        self.command("page.soft", index=4)
        self.command("page.push")
        self.song.current_song_time, self.song.is_playing = 76., True
        self.assertTrue(self.song.view.follow_song)
        state = self.snapshot()
        self.assertTrue(state["wide"])
        self.assertEqual(state["viewStart"], 64.)
        self.song.current_song_time = 1.
        self.assertEqual(self.snapshot()["viewStart"], 0.)

    def test_manual_horizontal_scroll_disables_follow_until_reenabled(self):
        self.song.is_playing = True
        for action, fields, offset in (
            ("page.axis", {"axis": "horizontal"}, 4.),
            ("page.bank", {}, 16.),
            ("page.nudge", {"index": 5}, 4.),
        ):
            with self.subTest(action=action):
                self.song.view.follow_song = True
                self.page.view_start = 0.
                self.assertTrue(self.command(action, delta=1, **fields))
                self.assertFalse(self.song.view.follow_song)
                self.assertEqual(self.snapshot()["viewStart"], offset)
                self.assertTrue(self.command("page.push"))
                self.assertEqual(self.snapshot()["viewStart"], 0.)

    def test_loop_actions_zoom_scroll_and_stale_command(self):
        self.song.cue_points = [Obj(time=0., name="Intro"), Obj(time=16., name="Chorus")]
        c = Clip(name="Hook", start=4., end=12.)
        c.is_arrangement_clip = True
        self.tracks[0].arrangement_clips = [c]
        self.song.view.detail_clip = c
        self.assertTrue(self.command("page.soft", index=0))  # Fit Loop
        self.assertEqual((self.song.loop, self.song.loop_start, self.song.loop_length), (True, 4., 8.))
        self.assertTrue(self.command("page.soft", index=2))  # Next Cue
        self.assertEqual(self.song.current_song_time, 16.)
        self.assertTrue(self.command("page.soft", index=1))  # Prev Cue
        self.assertEqual(self.song.current_song_time, 0.)
        self.song.back_to_arranger = True
        self.assertEqual(self.page.snapshot(self.pages, self.song)["softLabels"][7], "◀ Arrangement")
        self.assertTrue(self.command("page.soft", index=7))
        self.assertFalse(self.song.back_to_arranger)
        self.command("page.soft", index=6)
        self.assertFalse(self.song.loop)
        self.song.current_song_time = 10.
        self.command("page.soft", index=7)
        self.assertEqual(self.song.loop_start, 8.)
        self.command("page.nudge", index=0, delta=1)
        self.assertEqual(self.song.loop_start, 12.)
        self.command("page.nudge", index=1, delta=-1, fine=True)
        self.assertEqual((self.song.loop_start, self.song.loop_length), (11., 9.))
        self.command("page.nudge", index=2, delta=1, fine=True)
        self.assertEqual(self.song.loop_length, 10.)
        self.command("page.nudge", index=3, delta=1, fine=True)
        self.assertEqual(self.song.current_song_time, 12.)
        self.command("page.nudge", index=4, delta=1)
        self.assertEqual(self.snapshot()["viewBars"], 16)
        self.command("page.bank", delta=1)
        self.command("page.axis", axis="horizontal", delta=-1)
        self.command("page.nudge", index=5, delta=-2)
        self.assertEqual(self.snapshot()["viewStart"], 20.)
        self.assertFalse(self.page.apply(self.pages, self.song, dict(action="page.soft", generation=-1, index=4)))

    def test_anchored_zoom_keeps_playhead_and_knobs_7_8_edit_track(self):
        self.page.view_bars = 8
        self.page.view_start = 64.
        self.song.current_song_time = 76.  # 3/8 across [64, 96)
        self.assertTrue(self.command("page.nudge", index=4, delta=-1))  # zoom in to 4 bars (16 beats)
        snap = self.snapshot()
        self.assertEqual(snap["viewBars"], 4)
        self.assertLessEqual(snap["viewStart"], 76.)
        self.assertGreater(snap["viewStart"] + 16., 76.)
        self.assertEqual(snap["tracks"][0]["group"], "A")
        self.assertEqual(snap["knobs"][6][0], "Vol")

        vol = self.tracks[0].mixer_device.volume
        before = vol.value
        self.assertTrue(self.command("page.touch", index=6, gesture="g1"))
        self.assertTrue(self.command("page.nudge", index=6, delta=5, gesture="g1"))
        self.assertGreater(vol.value, before)
        self.assertTrue(self.command("page.release", index=6, gesture="g1"))

    def test_arrange_mode_unifies_clip_target_audio_view_and_drum_clear(self):
        drums = track("Drums", input_routing_type=Obj(display_name="MK3 Performance"),
                      input_routing_channel=Obj(display_name="All Channels"), current_monitoring_state=1,
                      clip_slots=[Obj(has_clip=False, clip=None, is_triggered=False)])
        bass = track("Bass", arm=False, input_routing_type=Obj(display_name="No Input"),
                     input_routing_channel=Obj(display_name="All Channels"), current_monitoring_state=1)
        rack = Obj(can_have_drum_pads=True, visible_drum_pads=[Obj(note=36, name="Kick", chains=[], mute=False, solo=False)] * 16,
                   view=Obj(selected_drum_pad=None))
        drums.devices = [rack]
        d_clip = Clip([note(36, 1.), note(38, 2.)], name="D", start=0., end=8.)
        d_clip.is_arrangement_clip = True
        d_clip.canonical_parent = drums
        d_clip.length = 8.
        d_clip.loop_end = 8.
        d_clip.remove_notes_by_id = lambda ids: setattr(d_clip, "removed", ids)
        d_clip.get_notes_extended = lambda p, c, s, sp: [Obj(note_id=99, pitch=p, start_time=1., duration=.25, velocity=100, mute=False)] if p == 36 else []
        b_clip = Clip([note(48, 0.5)], name="B", start=0., end=8.)
        b_clip.is_arrangement_clip = True
        b_clip.canonical_parent = bass
        drums.arrangement_clips = [d_clip]
        bass.arrangement_clips = [b_clip]
        s = song(drums, bass)
        s.view.selected_track = bass
        app = Obj(view=Obj(is_view_visible=lambda name: name == "Arranger"))
        t = Transport(application=lambda: app)
        t.pages.mode = "Arrange"
        t.pages.arranger = True
        t.pages.route_track = drums
        # Split ClipView must follow the selected track's Arrange target (`b_clip`), not armed `drums`!
        self.assertEqual(ClipViewReader().snapshot(s, t.pages)["name"], "B")
        # Audio clip returns isAudio=True with metadata instead of None.
        audio = Obj(name="Vox", is_midi_clip=False, is_arrangement_clip=True, start_time=0., end_time=8.,
                    length=8., looping=False, file_path="/tmp/vox.wav", gain_display_string="-2.0 dB",
                    pitch_coarse=3, warping=True, muted=False, color=0x33AAFF, canonical_parent=bass)
        bass.arrangement_clips = [audio]
        s.view.detail_clip = audio
        av = ClipViewReader().snapshot(s, t.pages)
        self.assertTrue(av["isAudio"])
        self.assertEqual((av["filePath"], av["gainText"], av["pitchCoarse"], av["warping"]), ("/tmp/vox.wav", "-2.0 dB", 3, True))
        # ERASE + Drum Pad clears the Arrangement clip on drums when on Drum mode.
        t.pages.mode = "Drum"
        snap = t.drum_controls.snapshot(s)
        s.begin_undo_step = lambda: None
        s.end_undo_step = lambda: None
        self.assertTrue(t.drum_controls.apply({"action": "drum.clear", "note": 36, "generation": snap["generation"]}, s, arranger=True, mode="Drum"))
        self.assertEqual(d_clip.removed, (99,))

    def test_clip_overlap_and_payload_budget(self):
        self.page.dense = True
        clip = Clip([note(36+i % 48, 4. + i / 100) for i in range(300)])
        self.song.view.detail_clip = clip
        self.pages.pad_mode = "Keys"
        self.pages.arranger = True
        label = '🎶' * 24 + '"'
        for item in self.tracks:
            item.name = label
            item.arrangement_clips = [Clip(name="Ends at start", start=-1., end=0.),
                                      Clip(name="Starts at end", start=32., end=33.)]
            item.arrangement_clips += [Clip(name=label, start=i / 10, end=i / 10 + .1) for i in range(40)]
        self.tracks[0].arrangement_clips.append(clip)
        page = self.page.snapshot(self.pages, self.song)
        self.assertEqual([len(row["clips"]) for row in page["arrange"]["tracks"]], [32] * 6)
        self.assertTrue(all(c[0] >= 0. and c[1] <= 32. for row in page["arrange"]["tracks"] for c in row["clips"]))
        clip_view = ClipViewReader().snapshot(self.song, self.pages)
        self.assertEqual(len(clip_view["notes"]), 256)
        self.assertLess(len(json.dumps(dict(page=page, clipView=clip_view), ensure_ascii=False).encode()), 32 * 1024)

    def test_view_toggle_swaps_grids_and_keeps_shared_pages(self):
        active = Obj(name="Session")
        view = Obj(show_view=lambda name: setattr(active, "name", name),
                   is_view_visible=lambda name: active.name == name)
        transport = Transport(application=lambda: Obj(view=view))
        self.assertTrue(transport.apply(dict(action="page.mode", mode="Arrange"), self.song))
        self.assertEqual((transport.pages.mode, active.name), ("Arrange", "Arranger"))
        self.assertTrue(transport.apply(dict(action="view.toggle_arranger"), self.song))
        self.assertEqual((transport.pages.mode, active.name), ("Session", "Session"))
        for mode, workspace, expected in (("Arrange", "", "Arranger"), ("Session", "Sections", "Arranger"),
                                          ("Session", "", "Session"), ("Session", "Patterns", "Session"),
                                          ("Keys", "", "Session")):
            self.assertTrue(transport.apply(dict(action="page.mode", mode=mode, workspace=workspace), self.song))
            self.assertEqual(active.name, expected)
        self.assertTrue(transport.apply(dict(action="view.toggle_arranger"), self.song))
        self.assertEqual((transport.pages.mode, active.name), ("Keys", "Arranger"))


class TimelineRefreshTests(unittest.TestCase):
    def setUp(self):
        self.track = track(arm=False)
        self.song = song(self.track)
        self.song.is_playing = True
        self.active = Obj(name="Arranger")
        view = Obj(is_view_visible=lambda name: name == self.active.name)
        self.transport = Transport(application=lambda: Obj(view=view))
        self.session = Session("timeline", incremental=True)

    def tick(self, seconds, beat):
        self.song.current_song_time = beat
        with patch("MK3Live.controller.time.monotonic", return_value=seconds), \
             patch("MK3Live.clip_view.time.monotonic_ns", return_value=int(seconds*1e9)):
            self.transport.tick(self.session, self.song)

    def add_clip(self, name, start, end, *, playing=True):
        clip = Clip(name=name, start=start, end=end)
        clip.is_arrangement_clip, clip.is_playing = True, playing
        clip.canonical_parent = self.track
        self.track.arrangement_clips.append(clip)
        return clip

    def test_desktop_view_listener_and_fallback_refresh_while_stopped(self):
        self.song.is_playing = False
        callbacks = []
        view = self.transport.application().view
        view.add_is_view_visible_listener = lambda name, cb: callbacks.append(cb)
        view.remove_is_view_visible_listener = lambda name, cb: callbacks.remove(cb)
        self.tick(10., 0.)
        self.assertTrue(self.transport.previous["arranger"])
        self.active.name = "Session"
        callbacks[0]()
        self.tick(10.004, 0.)
        self.assertFalse(self.transport.previous["arranger"])
        self.active.name = "Arranger"
        self.tick(10.025, 0.)
        self.assertTrue(self.transport.previous["arranger"])
        self.transport.disconnect()
        self.assertFalse(callbacks)

    def test_note_cache_tracks_listener_edits_recording_and_resync(self):
        clip = self.add_clip("Notes", 0., 16.)
        edited = observe(clip, "notes")
        with patch.object(clip, "get_notes_extended", wraps=clip.get_notes_extended) as read:
            self.tick(10., 0.)
            self.tick(10.25, .5)
            self.assertEqual(read.call_count, 1)
            clip.notes = [note(70, 5.)]
            edited[0]()
            self.tick(10.26, .52)
            self.assertEqual(self.transport.previous["clipView"]["notes"][0][0], 70)
            self.assertEqual(read.call_count, 2)
            self.session.resync.set()
            self.tick(10.27, .54)
            self.assertEqual(read.call_count, 3)
            clip.is_overdubbing = True
            self.tick(10.52, 1.)
            self.tick(10.78, 1.5)
            self.assertEqual(read.call_count, 5)

    def test_no_note_cache_without_listener(self):
        clip = self.add_clip("Unwatched", 0., 16.)
        self.tick(10., 0.)
        clip.notes = [note(64, 5.)]
        self.tick(10.25, .5)
        self.assertEqual(self.transport.previous["clipView"]["notes"][0][0], 64)

    def test_arrange_follow_and_clip_handoff_refresh_before_reconciliation(self):
        self.add_clip("First", 30., 32.)
        self.add_clip("Second", 32., 36.)
        self.song.view.follow_song = True
        self.tick(10., 31.75)
        self.transport.pages.mode = "Arrange"
        self.transport.listeners.structure()
        self.tick(10.125, 31.75)
        self.assertEqual(self.transport.previous["clipView"]["name"], "First")
        self.assertEqual(self.transport.previous["page"]["arrange"]["viewStart"], 0.)

        self.tick(10.365, 32.25)
        self.assertEqual(self.transport.previous["clipView"]["name"], "First")
        self.tick(10.375, 32.5)
        self.assertEqual(self.transport.previous["clipView"]["name"], "Second")
        self.assertEqual(self.transport.previous["page"]["arrange"]["viewStart"], 32.)
        self.assertEqual(self.transport.reconcile_at, 11.)

    def test_arrangement_clip_view_refreshes_in_a_gap_and_with_a_stopped_clip(self):
        self.add_clip("Stopped", 8., 12., playing=False)
        self.add_clip("Playing", 12., 16.)
        self.tick(10., 6.)
        self.assertEqual(self.transport.pages.mode, "Drum")
        self.assertIsNone(self.transport.previous["clipView"])

        self.tick(10.125, 8.)
        self.assertIsNone(self.transport.previous["clipView"])
        self.tick(10.25, 8.25)
        self.assertEqual(self.transport.previous["clipView"]["name"], "Stopped")
        self.assertFalse(self.transport.previous["clipView"]["playing"])
        self.tick(10.5, 12.)
        self.assertEqual(self.transport.previous["clipView"]["name"], "Playing")
        self.assertEqual(self.transport.reconcile_at, 11.)

        self.song.is_playing = False
        self.transport.listeners.changed()
        self.tick(10.625, 12.)
        self.assertIsNone(self.transport.next_timeline)
        with patch.object(self.transport.clip_reader, "snapshot", wraps=self.transport.clip_reader.snapshot) as read:
            self.tick(10.875, 12.)
            read.assert_not_called()

    def test_session_clip_view_does_not_add_a_timeline_refresh(self):
        self.active.name = "Session"
        self.tick(10., 6.)
        self.assertIsNone(self.transport.next_timeline)
        with patch.object(self.transport.clip_reader, "snapshot", wraps=self.transport.clip_reader.snapshot) as read:
            self.tick(10.25, 6.5)
            read.assert_not_called()


if __name__ == "__main__":
    unittest.main()
