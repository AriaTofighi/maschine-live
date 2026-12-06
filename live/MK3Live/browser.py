from itertools import islice
from pathlib import Path
from urllib.parse import unquote, urlparse
import time
import xml.etree.ElementTree as ET


def places_roots(config):
    # Read the running Live version's small local library preferences on Browser entry.
    try:
        folders = ET.parse(config).findall("./ContentLibrary/UserFolderInfoList/UserFolderInfo")
    except (OSError, ET.ParseError):
        return {}
    roots = {}
    for folder in folders:
        raw = folder.find("Path")
        if raw is None:
            continue
        path = Path(raw.get("Value", ""))
        display = folder.find("DisplayName")
        label = (display.get("Value") if display is not None else None) or path.name
        if path.is_absolute():
            roots[label] = None if label in roots else path
    return roots


class Places:
    def __init__(self, provider=None, config=None):
        self.config = config
        self.roots = {}
        self.provider = provider
        self.stack = []
        self.entries = []
        self.iterator = None
        self.index = 0
        self.due = None
        self.previewing = False
        self.status = ""

    def stop(self):
        self.due = None
        if self.previewing:
            self.previewing = False
            try:
                self.provider().stop_preview()
            except (RuntimeError, AttributeError, TypeError):
                pass

    def close(self):
        try:
            self.stop()
        finally:
            self.roots.clear()
            self.stack.clear()
            self.entries.clear()
            self.iterator = None
            self.index = 0
            self.status = ""

    def browse(self):
        if self.iterator is None:
            if self.stack:
                self.iterator = iter(self.stack[-1][0].iter_children)
            else:
                browser = self.provider()
                if self.config is not None:
                    self.roots = places_roots(self.config())
                roots = list(browser.user_folders) + [browser.user_library]
                self.iterator = iter(roots)
        # Fetch only the visible bank on a Live callback.
        need = (self.index // 8 + 1) * 8 - len(self.entries)
        if need > 0:
            self.entries.extend(islice(self.iterator, need))
        self.index = min(self.index, max(0, len(self.entries)-1))
        return self.entries[self.index] if self.entries else None

    def local_file(self, item):
        if item is None:
            return None
        uri = urlparse(str(item.uri))
        if uri.scheme == "file" and uri.netloc in ("", "localhost"):
            return Path(unquote(uri.path))
        if not uri.scheme and Path(str(item.uri)).is_absolute():
            return Path(str(item.uri))
        if not self.stack:
            return None
        root = self.stack[0][0]
        root_uri = urlparse(str(root.uri))
        if root_uri.scheme == "file" and root_uri.netloc in ("","localhost"):
            base = Path(unquote(root_uri.path))
        elif str(root.uri) == str(self.provider().user_library.uri):
            base = Path(__file__).resolve().parents[2]
        else:
            base = self.roots.get(str(root.name))
            if base is None:
                return None
        parts = [str(entry.name) for entry, *_ in self.stack[1:]] + [str(item.name)]
        if any(p in ("", ".", "..") or "/" in p for p in parts):
            return None
        return base.joinpath(*parts)

    def selection_changed(self):
        self.stop()
        self.status = ""
        self.due = time.monotonic() + 0.18

    def snapshot(self, pages, song, audition=True):
        if self.provider is None:
            return dict(mode="Browser", generation=pages.generation, title="Browser unavailable")
        item = self.browse()
        track, slot = song.view.selected_track, song.view.highlighted_clip_slot
        device = track.view.selected_device
        path = self.local_file(item) if item and not item.is_folder else None
        sample = path and path.suffix.lower() in (".wav", ".wave", ".aiff", ".aif")
        audio_target = bool(sample and slot is not None and track.has_audio_input and slot in track.clip_slots and
                            not slot.has_clip and not track.is_frozen)
        preset = bool(item and not item.is_folder and item.is_loadable and any(text.lower().endswith((".adg", ".adv")) for text in (str(item.name), unquote(str(item.uri)))))
        preset_target = bool(preset and track.has_midi_input and not track.is_frozen and
                             getattr(self.provider(), "hotswap_target", None) is None)
        self.target = "audio" if audio_target else "preset" if preset_target else None
        pages.bind(("Browser", str(item.uri) if item else "", track, slot, device, self.target))
        if audition and self.due is not None and time.monotonic() >= self.due:
            self.due = None
            if item and not item.is_folder:
                try:
                    self.provider().preview_item(item)
                    self.previewing = True
                    self.status = "Preview requested"
                except (RuntimeError, AttributeError, TypeError):
                    self.status = "Preview unavailable"
        bank = self.index // 8 * 8
        rows = [dict(label=str(e.name)[:40], value="Folder" if e.is_folder else "", selected=i+bank == self.index)
                for i,e in enumerate(self.entries[bank:bank+8])]
        if audio_target:
            number = list(track.clip_slots).index(slot) + 1
            load = "D8 Load into empty audio slot · %s · Scene %d" % (str(track.name)[:24], number)
        elif preset_target:
            load = "D8 Load preset · " + str(track.name)[:24]
        else:
            load = "D8 Load unavailable"
        return dict(mode="Browser", generation=pages.generation, title=str(item.name)[:48] if item else "Empty folder",
                    rows=rows, softKeys=([6, 7] if self.target else [6]), footer=load, preview=self.status or "4D: browse · Push: open · D7: cancel preview",
                    localFile=str(path)[:2048] if sample else None)

    def apply(self, pages, song, cmd):
        self.snapshot(pages, song, audition=False)
        if self.provider is None or cmd.get("generation") != pages.generation:
            return False
        action, delta, i = cmd["action"], cmd.get("delta", 0), cmd.get("index")
        item = self.browse()
        if action == "page.axis" and type(delta) is int:
            self.index = max(0, min(len(self.entries) + 7, self.index + delta))
            self.browse()
            self.selection_changed()
            return True
        if action == "page.bank" and delta < 0:
            if not self.stack:
                return False
            _, self.index, self.entries, self.iterator = self.stack.pop()
            self.selection_changed()
            return True
        elif action in ("page.bank", "page.push") and item and item.is_folder:
            self.stack.append((item, self.index, self.entries, self.iterator))
            self.index = 0
        elif action == "page.soft" and i == 6:
            self.stop()
            self.status = "Preview stopped"
            return True
        elif action == "page.push" and item:
            self.selection_changed()
            return True
        elif action == "page.soft" and i == 7 and item and self.target:
            self.stop()
            slot = song.view.highlighted_clip_slot
            if self.target == "audio":
                path = self.local_file(item)
                if not path.is_file():
                    self.status = "Sample unavailable"
                    return False
                slot.create_audio_clip(str(path))
                if not slot.has_clip:
                    self.status = "Load unconfirmed"
                    return False
            else:
                track = song.view.selected_track
                before = tuple(track.devices)
                self.provider().load_item(item)
                if tuple(track.devices) == before:
                    self.status = "Preset load requested · verify in Live"
                    return True
            self.status = "Loaded " + str(item.name)[:32]
            return True
        else:
            return False
        self.entries = []
        self.iterator = None
        self.selection_changed()
        return True
