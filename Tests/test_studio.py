import unittest
from types import SimpleNamespace as Obj
import virtual_live
from MK3Live.events import automate, edit_notes
from MK3Live.pages import Pages
from MK3Live.studio import Studio
from MK3Live.automation_pass import AutomationPass
from MK3Live.interop import EditUnavailable


class StudioTests(unittest.TestCase):
    def setUp(self):
        self.undos = []
        self.p = Obj(value=0.25, min=-1, max=1, is_enabled=True, name="Pan")
        self.track = Obj(
            name="Bass",
            devices=[],
            view=Obj(selected_device=None),
            mute=False,
            solo=False,
            mixer_device=Obj(volume=self.p, panning=self.p, sends=[]),
            can_be_armed=True,
            current_monitoring_state=1,
        )
        self.song = Obj(
            view=Obj(selected_track=self.track, highlighted_clip_slot=None),
            tracks=[self.track],
            begin_undo_step=lambda: self.undos.append(1),
            end_undo_step=lambda: self.undos.append(-1),
            signature_numerator=4,
            signature_denominator=4,
            current_song_time=0,
            is_playing=True,
            loop=False,
            session_automation_record=False,
        )

    def test_automation_prerequisites_and_unexpected_live_errors_have_distinct_messages(self):
        self.song.record_mode = False
        with self.assertRaisesRegex(EditUnavailable, "Start Arrangement recording"):
            AutomationPass(self.song, self.p, None, False)
        pages = Pages()
        def stale_binding(*args):
            raise RuntimeError("private wrapper error")
        pages.studio.bind = stale_binding
        self.assertFalse(pages.studio.apply(pages, self.song, dict(action="page.soft")))
        self.assertEqual(pages.notice, "Live refused the edit")

    def test_automation_is_scaled_and_grouped(self):
        values = []
        env = Obj(insert_step=lambda *args: values.append(args))
        clip = Obj(automation_envelope=lambda p: None, create_automation_envelope=lambda p: env)
        automate(self.song, clip, self.p, 2, 3, 0, 1, 3)
        self.assertEqual(values, [(2, 1, -1), (3, 1, 0), (4, 1, 1)])
        self.assertEqual(self.undos, [1, -1])
        clip.is_arrangement_clip = True
        automate(self.song, clip, self.p, 2, 3, 0, 1, 3)
        self.assertEqual(len(values), 3)

    def test_studio_pages(self):
        pages = Pages()
        for kind in Studio.kinds:
            self.assertTrue(pages.apply(dict(action="page.mode", mode="Channel", workspace=kind), self.song))
            data = pages.snapshot(self.song)
            self.assertEqual(len(data["softLabels"]), 8)
            self.assertEqual(data["workspace"], kind)
            self.assertFalse(
                pages.apply(dict(action="page.soft", generation=data["generation"] - 1, index=1), self.song)
            )

    def test_encoder_picks_the_effect_on_chain_and_does_nothing_on_lock(self):
        pages = Pages()
        self.assertTrue(pages.apply(dict(action="page.mode", mode="Channel", workspace="Chain"), self.song))
        gen = pages.snapshot(self.song)["generation"]
        before = pages.studio.fx
        self.assertTrue(pages.apply(dict(action="page.axis", axis="horizontal", delta=1, generation=gen), self.song))
        self.assertEqual(pages.studio.fx, before + 1)
        self.assertFalse(pages.apply(dict(action="page.axis", axis="vertical", delta=1, generation=gen), self.song))
        self.assertTrue(pages.apply(dict(action="page.mode", mode="Channel", workspace="Lock"), self.song))
        gen = pages.snapshot(self.song)["generation"]
        self.assertFalse(pages.apply(dict(action="page.axis", axis="horizontal", delta=1, generation=gen), self.song))

    def test_events_sends_where_the_clip_is_playing(self):
        studio = Studio()
        self.song.tempo = 120.0
        clip = Obj(is_midi_clip=True, looping=True, loop_start=4.0, loop_end=12.0, length=16.0,
                   is_playing=True, playing_position=6.5)
        clock = studio.playhead_clock(self.song, clip)
        self.assertEqual((clock["beat"], clock["length"], clock["playing"], clock["tempo"]), (2.5, 8.0, True, 120.0))
        self.song.is_playing = False
        self.assertFalse(studio.playhead_clock(self.song, clip)["playing"])
        self.assertIsNone(studio.playhead_clock(self.song, Obj(is_midi_clip=False)))
        self.song.is_playing = True
        audio = Obj(is_midi_clip=False, looping=True, loop_start=0.0, loop_end=8.0, length=8.0,
                    is_playing=True, playing_position=3.0)
        self.assertEqual(studio.playhead_clock(self.song, audio, allow_audio=True)["beat"], 3.0)

    def test_velocity_ramp(self):
        notes = [Obj(velocity=65, start_time=x) for x in range(3)]
        clip = Obj(looping=True, loop_start=0, loop_end=4, apply_note_modifications=lambda v: None)
        edit_notes(self.song, clip, notes, "Ramp", 20)
        self.assertEqual([n.velocity for n in notes], [65, 75, 85])

    def test_morph_tracks(self):
        tool = Studio()
        tool.lock(self.song, self.track, 0, 0)
        self.p.value = 0.75
        tool.lock(self.song, self.track, 2, 0)
        tool.lock(self.song, self.track, 1, 0)
        tool.lock(self.song, self.track, 5, 0)
        self.song.current_song_time = 8
        tool.tick(self.song)
        self.assertAlmostEqual(self.p.value, 0.5)

    def test_scale_and_markers(self):
        from MK3Live.events import adjust_marker

        self.song.scale_intervals = [0, 2, 4, 5, 7, 9, 11]
        self.song.root_note = 0
        notes = [Obj(pitch=x, start_time=0) for x in [60, 64, 67]]
        clip = Obj(looping=True, loop_start=0, loop_end=4, apply_note_modifications=lambda v: None)
        edit_notes(self.song, clip, notes, "Scale", 1)
        self.assertEqual([n.pitch for n in notes], [62, 65, 69])
        adjust_marker(clip, 3, -16, False)
        adjust_marker(clip, 2, 64, False)
        self.assertEqual((clip.loop_start, clip.loop_end), (0, 3))

    def test_auto_write_only_arms_during_record_and_restores_on_disconnect(self):
        t = virtual_live.Transport()
        t.pages.mode = "Channel"
        t.pages.channel_state(self.song)
        self.song.record_mode = False
        cmd = dict(action="page.nudge", index=1, generation=t.pages.generation, delta=4, punch=True)
        self.assertFalse(t.apply(cmd, self.song))
        self.assertFalse(self.song.session_automation_record)
        self.song.record_mode = True
        self.assertFalse(t.apply(dict(cmd, generation=-1), self.song))
        self.assertFalse(self.song.session_automation_record)
        self.assertTrue(t.apply(cmd, self.song))
        self.assertTrue(self.song.session_automation_record)
        t.disconnect()
        self.assertFalse(self.song.session_automation_record)
        self.song.session_automation_record = True
        t.pages.mode = "Channel"
        t.pages.channel_state(self.song)
        self.assertTrue(t.apply(dict(cmd, generation=t.pages.generation), self.song))
        t.apply(dict(action="transport.auto_end"), self.song)
        self.assertTrue(self.song.session_automation_record)

    def test_pad_swap_refuses_a_changed_target(self):
        from MK3Live.browser import Places

        loaded = []
        sample = Obj(name="Kick.wav", uri="file:///tmp/Kick.wav", is_folder=False, is_loadable=True)
        pad = Obj(name="Kick")
        browser = Obj(
            hotswap_target=pad, samples=sample, user_library=sample, user_folders=[], load_item=loaded.append
        )
        places = Places(lambda: browser)
        self.track.is_frozen = False
        pages = Pages()
        places.start_pad_swap(self.track, pad, Obj(name="Simpler"))
        frame = places.snapshot(pages, self.song)
        self.assertEqual(frame["softLabels"][-1], "Load")
        browser.hotswap_target = Obj(name="Rack")
        self.assertFalse(
            places.apply(pages, self.song, dict(action="page.soft", index=7, generation=frame["generation"]))
        )
        self.assertFalse(loaded)

    def test_effect_shortcuts_preserve_original_banks_and_missing_slots(self):
        from MK3Live.banks import device_banks

        names = ["Device On", "Release", "Ratio", "Threshold", "Attack", "Dry/Wet"]
        device = Obj(class_name="Compressor2", parameters=[Obj(name=n) for n in names])
        banks = device_banks(device)
        self.assertEqual(banks[0][0], "Dynamics")
        self.assertEqual(
            [p.name if p else None for p in banks[0][1]],
            ["Threshold", "Ratio", "Attack", "Release", None, None, None, "Dry/Wet"],
        )
        self.assertGreater(len(banks), 1)

    def test_envelope_readback_samples_inside_steps_at_nonzero_loop_start(self):
        pages = Pages()
        pages.last_param = (self.p, 1)
        env = Obj(value_at_time=lambda t: 0 if t <= 2 else -1 if t <= 4 else 1)
        clip = Obj(is_arrangement_clip=False, looping=True, loop_start=2, loop_end=6,
                   automation_envelope=lambda p: env)
        slot = Obj(has_clip=True, clip=clip)
        self.track.clip_slots = [slot]
        self.song.view.highlighted_clip_slot = slot
        pages.apply(dict(action="page.mode", mode="Channel", workspace="Automation"), self.song)
        self.assertEqual(pages.snapshot(self.song)["picture"][3:], [0] * 32 + [1] * 32)
