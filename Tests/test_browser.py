from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace as Obj
from unittest import TestCase
from unittest.mock import Mock, patch

import virtual_live  # Makes the Remote Script package importable outside Live.
from MK3Live.pages import Pages
from MK3Live.controller import Transport


class BrowserTests(TestCase):
    def setUp(self):
        temp = TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)
        self.items = []
        for i in range(12):
            file = self.folder / ("%02d.wav" % i)
            file.touch()
            self.items.append(Obj(name=file.name, uri=file.as_uri(), is_folder=False, is_loadable=True))
        self.root = Obj(name="Bench", is_folder=True, uri=self.folder.as_uri(), iter_children=iter(self.items))
        self.browser = Obj(user_folders=[self.root], user_library=self.root, preview_item=Mock(), stop_preview=Mock())
        self.slot = Obj(has_clip=False)
        self.slot.create_audio_clip = lambda path: setattr(self.slot, "has_clip", Path(path).is_file())
        self.track = Obj(name="Audio", has_audio_input=True, has_midi_input=False, is_frozen=False,
                         clip_slots=[self.slot], view=Obj(selected_device=None))
        self.song = Obj(view=Obj(selected_track=self.track, highlighted_clip_slot=self.slot))
        self.pages = Pages(browser=lambda: self.browser)
        self.pages.apply(dict(action="page.mode", mode="Browser"), self.song)
        with patch("MK3Live.browser.time.monotonic", return_value=1):
            self.command("push")

    def command(self, action, **fields):
        state = self.pages.snapshot(self.song)
        return self.pages.apply(dict(action="page." + action, generation=state["generation"], **fields), self.song)

    def test_debounce_cancel_and_restore_folder(self):
        self.assertEqual(len(self.pages.places.entries), 0)
        with patch("MK3Live.browser.time.monotonic", return_value=1):
            for _ in range(3):
                self.command("axis", delta=1)
        with patch("MK3Live.browser.time.monotonic", return_value=2):
            state = self.pages.snapshot(self.song)
            self.assertEqual(len(state["rows"]), 8)
            self.browser.preview_item.assert_called_once_with(self.items[3])
            self.command("axis", delta=6)
            self.browser.stop_preview.assert_called_once()
            self.assertEqual(self.pages.snapshot(self.song)["title"], "09.wav")
            self.command("bank", delta=-1)
            self.assertEqual(self.pages.snapshot(self.song)["title"], "Bench")
            self.pages.close()
            self.assertIsNone(self.pages.places.due)

    def test_encoder_tilt_left_goes_to_parent_and_right_opens(self):
        with patch("MK3Live.browser.time.monotonic", return_value=1):
            # Turning the encoder also arrives as a horizontal axis, but without tilt it only scrolls.
            self.assertTrue(self.command("axis", axis="horizontal", delta=3))
            self.assertTrue(self.command("axis", axis="horizontal", delta=-1))
            self.assertEqual(self.pages.snapshot(self.song)["title"], "02.wav")
            self.assertTrue(self.command("axis", axis="horizontal", delta=-1, tilt=True))
            self.assertEqual(self.pages.snapshot(self.song)["title"], "Bench")
            self.assertFalse(self.command("axis", axis="horizontal", delta=-1, tilt=True))   # Already at Places.
            self.root.iter_children = iter(self.items)
            self.assertTrue(self.command("axis", axis="horizontal", delta=1, tilt=True))
            self.assertEqual(self.pages.snapshot(self.song)["title"], "00.wav")

    def test_virtual_places_uri_resolves_unique_configured_folder(self):
        self.pages.places.close()
        config = self.folder / "Library.cfg"
        config.write_text('<Ableton><ContentLibrary><UserFolderInfoList><UserFolderInfo><Path Value="%s"/>'
                          '<DisplayName Value="Bench"/></UserFolderInfo></UserFolderInfoList></ContentLibrary></Ableton>' % self.folder)
        self.pages.places.config = lambda: config
        self.root.uri = "userfolder:1"
        self.browser.user_library = Obj(uri="userlibrary:", is_folder=True, name="Library")
        self.root.iter_children = iter(self.items)
        self.items[0].uri = "query:sample"
        self.command("push")
        self.assertEqual(self.pages.snapshot(self.song)["localFile"], str(self.folder / "00.wav"))

    def test_load_revalidates_destination_and_file(self):
        state = self.pages.snapshot(self.song)
        self.assertIn("empty audio slot", state["footer"])
        self.track.is_frozen = True
        self.assertFalse(self.pages.apply(dict(action="page.soft", index=7, generation=state["generation"]), self.song))
        self.track.is_frozen = False
        self.assertTrue(self.command("soft", index=7))
        self.assertTrue(self.slot.has_clip)
        self.assertFalse(self.command("soft", index=7))
        self.slot.has_clip = False
        (self.folder / "00.wav").unlink()
        self.assertFalse(self.command("soft", index=7))

    def test_load_audio_sample_to_arrangement_timeline(self):
        loaded = []
        self.track.create_audio_clip = lambda path, pos: loaded.append((Path(path).name, pos))
        self.song.loop = True
        self.song.loop_start = 16.0
        self.song.signature_numerator = 4
        self.song.signature_denominator = 4
        self.song.begin_undo_step = lambda: None
        self.song.end_undo_step = lambda: None
        self.pages.arranger = True
        state = self.pages.snapshot(self.song)
        self.assertIn("at bar 5", state["footer"])
        self.assertTrue(self.command("soft", index=7))
        self.assertEqual(loaded, [("00.wav", 16.0)])

    def test_live_categories_and_devices_open_like_folders(self):
        # Live reports is_folder False for category roots and devices, yet both hold presets.
        preset = Obj(name="Bass.adv", uri="query:Synths#Operator:Bass.adv", is_folder=False, is_loadable=True,
                     is_device=False, iter_children=[])
        operator = Obj(name="Operator", uri="query:Synths#Operator", is_folder=False, is_loadable=True,
                       is_device=True, iter_children=[preset])
        instruments = Obj(name="Instruments", uri="query:Synths", is_folder=False, is_loadable=False,
                          is_device=False, iter_children=[operator])
        self.pages.places.close()
        self.browser.instruments = instruments
        self.browser.preview_item.reset_mock()
        self.track.has_midi_input, self.track.has_audio_input, self.track.devices = True, False, []
        self.browser.load_item = lambda item: self.track.devices.append(item)
        with patch("MK3Live.browser.time.monotonic", return_value=5):
            state = self.pages.snapshot(self.song)
        self.assertEqual(state["title"], "Instruments")
        self.assertEqual(state["rows"][0]["value"], "Folder")
        self.assertEqual(state["softLabels"][3], "Open")
        self.assertEqual(state["softLabels"][7], "")
        self.assertNotIn("Can’t load", state["footer"])
        self.browser.preview_item.assert_not_called()

        with patch("MK3Live.browser.time.monotonic", return_value=6):
            self.assertTrue(self.command("push"))
        with patch("MK3Live.browser.time.monotonic", return_value=7):
            state = self.pages.snapshot(self.song)
        self.assertEqual(state["title"], "Operator")
        self.assertEqual(state["rows"][0]["value"], "Folder")
        self.assertEqual((state["softLabels"][3], state["softLabels"][7]), ("Open", "Load"))
        self.browser.preview_item.assert_not_called()
        self.assertTrue(self.command("soft", index=7))
        self.assertEqual(self.track.devices, [operator])

        with patch("MK3Live.browser.time.monotonic", return_value=8):
            self.assertTrue(self.command("soft", index=3))
        with patch("MK3Live.browser.time.monotonic", return_value=9):
            state = self.pages.snapshot(self.song)
        self.assertEqual(state["title"], "Bass.adv")
        self.assertEqual(state["softLabels"][3], "")
        self.browser.preview_item.assert_called_once_with(preset)
        self.assertTrue(self.command("soft", index=7))
        self.assertEqual(self.track.devices, [operator, preset])

    def test_preset_and_track_shortcut(self):
        item = self.items[0]
        item.name = "Pigments.adg"
        item.uri = (self.folder / item.name).as_uri()
        self.track.has_midi_input = True
        self.track.devices = []
        self.browser.load_item = lambda item: self.track.devices.append(item)
        self.assertTrue(self.command("soft", index=7))
        self.assertEqual(self.track.devices, [item])
        self.browser.hotswap_target = object()
        self.assertFalse(self.command("soft", index=7))
        target, armed = Obj(name="Drums", arm=False), Obj(name="Performance", arm=True)
        song = Obj(tracks=[target, armed], view=Obj(selected_track=armed))
        transport = Transport()
        transport.pages.mode = "Device"
        command = dict(action="edit.drums", track="Drums")
        self.assertTrue(transport.apply(command, song))
        self.assertIs(song.view.selected_track, target)
        self.assertFalse(target.arm)
        self.assertTrue(armed.arm)
        self.assertEqual(transport.pages.mode, "Drum")
        song.tracks.append(Obj(name="Drums"))
        self.assertFalse(transport.apply(command, song))

    def test_pigments_load_exits_readonly_hotswap_and_replaces_in_one_undo_step(self):
        class ReadOnlyHotSwapBrowser:
            def __init__(self, root):
                self.user_library = root
                self._hotswap = object()
                self.loaded = []
                self.devices = None   # The selected track's device list: Live adds what it loads.

            @property
            def hotswap_target(self):
                return self._hotswap

            def stop_preview(self):
                pass

            def load_item(self, item):
                self.loaded.append(item)
                if self.devices is not None:
                    self.devices.append(item)

        preset = Obj(name="Warm Pad.adg", is_folder=False, is_loadable=True)
        root = Obj(name="User Library", iter_children=[Obj(name="Presets", iter_children=[preset])])
        browser = ReadOnlyHotSwapBrowser(root)

        # Without an application hook to exit Hot-Swap, refuse rather than overwrite the wrong track.
        track2 = Obj(name="Synth 2", has_midi_input=True, is_frozen=False, devices=[])
        song = Obj(view=Obj(selected_track=track2), undo=[])
        song.begin_undo_step = lambda: song.undo.append("begin")
        song.end_undo_step = lambda: song.undo.append("end")

        places_no_app = Pages(browser=lambda: browser).places
        self.assertFalse(places_no_app.load_user_library_path(["Presets", "Warm Pad.adg"], song))
        self.assertIn("Hot-Swap", places_no_app.status)
        self.assertEqual(browser.loaded, [])

        # With an application hook, toggle_browse clears Hot-Swap and replaces existing Pigments cleanly.
        focused = []
        app_view = Obj(
            toggle_browse=lambda: setattr(browser, "_hotswap", None),
            focus_view=lambda name: focused.append(name),
        )
        old_pigments = Obj(name="MK3 Pigments", can_have_chains=False)
        track2.devices = [old_pigments]
        browser.devices = track2.devices
        deleted = []
        track2.delete_device = lambda idx: deleted.append(track2.devices.pop(idx))
        places = Pages(browser=lambda: browser, application=lambda: Obj(view=app_view)).places
        self.assertTrue(places.load_user_library_path(["Presets", "Warm Pad.adg"], song))
        self.assertIsNone(browser.hotswap_target)
        self.assertEqual(deleted, [old_pigments])
        self.assertEqual(browser.loaded, [preset])
        self.assertEqual(song.undo, ["begin", "end"])
        self.assertIn("Detail/DeviceChain", focused)
        self.assertEqual(places.status, "Loaded Warm Pad.adg → Synth 2")

    def test_native_browser_exits_other_track_hotswap_focuses_device_chain_and_guards_midi_categories(self):
        class CrossTrackHotSwapBrowser:
            def __init__(self, target_dev, sounds):
                self._hotswap = target_dev
                self.sounds = sounds
                self.user_folders = []
                self.user_library = Obj(name="User Library", is_folder=True, uri="userlibrary:", iter_children=[])
                self.loaded_onto = []

            @property
            def hotswap_target(self):
                return self._hotswap

            def preview_item(self, item):
                pass

            def stop_preview(self):
                pass

            def load_item(self, item):
                # Simulate Live loading onto hotswap_target's track if Hot-Swap wasn't cleared!
                target = self._hotswap.canonical_parent if self._hotswap is not None else song.view.selected_track
                target.devices.append(item)
                self.loaded_onto.append(target.name)

        preset = Obj(name="Warm Keys.adg", uri="query:Sounds#WarmKeys", is_folder=False, is_loadable=True,
                     is_device=False, iter_children=[])
        sounds = Obj(name="Sounds", uri="query:Sounds", is_folder=False, is_loadable=False,
                     is_device=False, iter_children=[preset])
        scene = object()
        slot_a, slot_b = Obj(has_clip=True), Obj(has_clip=False)
        dev_a = Obj(name="Analog")
        track_a = Obj(name="Track A", has_midi_input=True, has_audio_input=False, is_frozen=False,
                      can_be_armed=True, arm=True, devices=[dev_a], clip_slots=[slot_a], view=Obj(selected_device=dev_a))
        dev_a.canonical_parent = track_a
        clip_a = Obj(name="Clip A", canonical_parent=track_a)
        track_b = Obj(name="Track B", has_midi_input=True, has_audio_input=False, is_frozen=False,
                      can_be_armed=True, arm=False, devices=[], clip_slots=[slot_b], view=Obj(selected_device=None))
        audio_c = Obj(name="Audio C", has_midi_input=False, has_audio_input=True, is_frozen=False,
                      can_be_armed=True, arm=False, devices=[], clip_slots=[], view=Obj(selected_device=None))
        browser = CrossTrackHotSwapBrowser(dev_a, sounds)
        song = Obj(tracks=[track_a, track_b, audio_c], visible_tracks=[track_a, track_b, audio_c], scenes=[scene],
                   view=Obj(selected_track=track_a, selected_scene=scene, highlighted_clip_slot=slot_a,
                            detail_clip=clip_a, select_device=lambda d: None))

        views = []
        def toggle_browse():
            # Only clears Hot-Swap when Track A (the owner of dev_a) is selected!
            if song.view.selected_track is track_a:
                browser._hotswap = None

        app_view = Obj(
            toggle_browse=toggle_browse,
            show_view=lambda name: views.append(("show", name)),
            focus_view=lambda name: views.append(("focus", name)),
        )
        transport = Transport(browser=lambda: browser, application=lambda: Obj(view=app_view))

        # Selecting Track B switches Detail view off Track A's clip and aligns highlighted_clip_slot.
        self.assertTrue(transport.apply(dict(action="track.select", index=1, autoArm=True), song))
        self.assertIs(song.view.selected_track, track_b)
        self.assertIs(song.view.highlighted_clip_slot, slot_b)
        self.assertIn(("show", "Detail/DeviceChain"), views)
        self.assertFalse(track_a.arm)
        self.assertTrue(track_b.arm)

        # Open Browser -> Sounds -> Warm Keys.adg and load onto Track B: exits Track A Hot-Swap and loads onto Track B!
        self.assertTrue(transport.apply(dict(action="page.mode", mode="Browser"), song))
        state = transport.pages.snapshot(song)
        self.assertTrue(transport.apply(dict(action="page.push", generation=state["generation"]), song))
        state = transport.pages.snapshot(song)
        self.assertEqual(state["title"], "Warm Keys.adg")
        self.assertTrue(transport.apply(dict(action="page.push", generation=state["generation"]), song))
        self.assertIsNone(browser.hotswap_target)
        self.assertIs(song.view.selected_track, track_b)
        self.assertEqual(track_a.devices, [dev_a])
        self.assertEqual(track_b.devices, [preset])
        self.assertEqual(browser.loaded_onto, ["Track B"])
        self.assertIn(("focus", "Detail/DeviceChain"), views)
        self.assertEqual(transport.message, "Loaded Warm Keys.adg → Track B")

        # Switching to Audio C rejects loading from the MIDI-only Sounds category.
        song.view.selected_track = audio_c
        state = transport.pages.snapshot(song)
        self.assertIn("MIDI track", state["footer"])
        self.assertEqual(state["softLabels"][7], "")
        self.assertFalse(transport.apply(dict(action="page.soft", index=7, generation=state["generation"]), song))

        # target_track mismatch cancels a delayed Pigments load rather than overwriting another track.
        self.assertFalse(transport.pages.places.load_user_library_path(["Presets", "Warm Pad.adg"], song, target_track="Track B"))
        self.assertIn("cancelled", transport.pages.places.status)

    def test_deferred_focus_then_load_waits_for_live_ui_to_settle(self):
        preset = Obj(name="Lush Pad.adg", uri="query:Sounds#LushPad", is_folder=False, is_loadable=True,
                     is_device=False, iter_children=[])
        sounds = Obj(name="Sounds", uri="query:Sounds", is_folder=False, is_loadable=False,
                     is_device=False, iter_children=[preset])
        dev_a = Obj(name="Old Synth")
        track_a = Obj(name="Track A", has_midi_input=True, has_audio_input=False, is_frozen=False,
                      devices=[dev_a], clip_slots=[], view=Obj(selected_device=dev_a))
        track_b = Obj(name="Track B", has_midi_input=True, has_audio_input=False, is_frozen=False,
                      devices=[], clip_slots=[], view=Obj(selected_device=None))
        song = Obj(tracks=[track_a, track_b], visible_tracks=[track_a, track_b], scenes=[],
                   view=Obj(selected_track=track_b, selected_scene=None, highlighted_clip_slot=None,
                            detail_clip=None, select_device=lambda d: None))

        # Simulate Live's UI focus lagging until the event loop runs between ticks!
        ui_focused_track = [track_a]
        logs = []

        class SettlingBrowser:
            def __init__(self):
                self.sounds = sounds
                self.user_folders = []
                self.user_library = Obj(name="User Library", is_folder=True, uri="userlibrary:", iter_children=[])
                self.hotswap_target = None

            def preview_item(self, item):
                pass

            def stop_preview(self):
                pass

            def load_item(self, item):
                ui_focused_track[0].devices.append(item)

        browser = SettlingBrowser()
        app_view = Obj(
            browse_mode=False,
            show_view=lambda name: None,
            focus_view=lambda name: None,
            is_view_visible=lambda name: True,
        )
        transport = Transport(browser=lambda: browser, application=lambda: Obj(view=app_view),
                              log=logs.append, defer_loads=True)
        self.assertTrue(transport.apply(dict(action="page.mode", mode="Browser"), song))
        state = transport.pages.snapshot(song)
        self.assertTrue(transport.apply(dict(action="page.push", generation=state["generation"]), song))
        state = transport.pages.snapshot(song)
        self.assertEqual(state["title"], "Lush Pad.adg")

        # Tilting 4-D encoder right on a leaf preset must NOT accidentally load it.
        self.assertFalse(transport.apply(dict(action="page.axis", axis="horizontal", delta=1, tilt=True,
                                              generation=state["generation"]), song))
        self.assertIsNone(transport.pages.places.pending_load)

        # Pressing 4-D Push schedules the load after focusing Track B (does NOT call load_item yet!).
        with patch("MK3Live.browser.time.monotonic", return_value=10.0):
            self.assertTrue(transport.apply(dict(action="page.push", generation=state["generation"]), song))
        self.assertIsNotNone(transport.pages.places.pending_load)
        self.assertEqual(track_a.devices, [dev_a])
        self.assertEqual(track_b.devices, [])

        # Before settle time elapses, tick_pending_load does nothing.
        with patch("MK3Live.browser.time.monotonic", return_value=10.03):
            self.assertFalse(transport.pages.places.tick_pending_load(song))

        # Live's GUI loop settles focus onto Track B between ticks.
        ui_focused_track[0] = track_b
        with patch("MK3Live.browser.time.monotonic", return_value=10.10):
            self.assertTrue(transport.pages.places.tick_pending_load(song))
        self.assertEqual(track_a.devices, [dev_a])
        self.assertEqual(track_b.devices, [preset])
        self.assertEqual(transport.pages.places.load_notice["text"], "Loaded Lush Pad.adg → Track B")
        self.assertTrue(any("exec push" in line for line in logs))

        # If the user switches tracks during the settle window, deferred load cancels cleanly!
        state = transport.pages.snapshot(song)
        with patch("MK3Live.browser.time.monotonic", return_value=20.0):
            self.assertTrue(transport.apply(dict(action="page.soft", index=7, generation=state["generation"]), song))
        song.view.selected_track = track_a
        with patch("MK3Live.browser.time.monotonic", return_value=20.10):
            self.assertTrue(transport.pages.places.tick_pending_load(song))
        self.assertEqual(track_a.devices, [dev_a])
        self.assertIn("cancelled", transport.pages.places.load_notice["text"])

    def test_stale_generation_logs_skip_and_unconfirmed_replace_completes(self):
        logs = []
        item = self.items[0]
        item.name = "Wavetable"
        item.is_device = True
        self.track.has_midi_input = True
        self.track.devices = []
        self.browser.load_item = lambda _item: None  # Synchronous noop (does not populate devices)
        places = Pages(browser=lambda: self.browser, log=logs.append).places
        pages = Pages(browser=lambda: self.browser, log=logs.append)
        pages.apply(dict(action="page.mode", mode="Browser"), self.song)
        state = pages.snapshot(self.song)

        # Stale generation on D8 logs a skip diagnostic rather than silently failing.
        self.assertFalse(pages.apply(dict(action="page.soft", index=7, generation=state["generation"] - 1), self.song))
        self.assertTrue(any("skip page.soft" in line for line in logs))

        # Replacing with device=None (empty track) where load_item leaves devices unchanged completes with False
        # instead of leaving callers (e.g. synth.insert) stuck in flight.
        done = []
        spec = dict(device=None, verb="New", on_done=lambda ok, msg, new: done.append((ok, msg, new)))
        self.assertTrue(places.begin_replacement(self.song, item, self.track, spec))
        self.assertEqual(len(done), 1)
        self.assertFalse(done[0][0])
        self.assertIsNone(done[0][2])
        self.assertIn("Load sent", done[0][1])
