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
