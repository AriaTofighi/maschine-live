from itertools import islice
from pathlib import Path
from typing import NamedTuple, Optional
from urllib.parse import unquote, urlparse
import time
import xml.etree.ElementTree as ET

from .interop import LIVE_ERRORS, same, undo_step
from .preset_loading import NOT_INDEXED, PresetLoading


# Live's own browser categories, listed before your Places so native devices load from the MK3.
CATEGORIES = ("sounds", "drums", "instruments", "audio_effects", "midi_effects")


def has_children(item):
    """Live's category roots and devices such as Operator report is_folder False but still hold presets."""
    if item is None:
        return False
    if getattr(item, "is_folder", False):
        return True
    try:
        children = getattr(item, "iter_children", None)
        return children is not None and next(iter(children), None) is not None
    except (AttributeError, RuntimeError, TypeError):
        return False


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



PRESET_EXTENSIONS = (".adg", ".adv", ".amxd", ".alc")


def display_name(name):
    """Live's browser hides the extension of its own preset files; so do the MK3 screens."""
    text = str(name)
    lower = text.lower()
    for ext in PRESET_EXTENSIONS:
        if lower.endswith(ext):
            return text[:-len(ext)]
    return text


class Selection(NamedTuple):
    item: object
    browser: object
    path: Optional[Path]
    destination: Optional[str]
    matches: bool
    loadable: bool
    midi_blocked: bool
    hotswap_blocked: bool


class Places(PresetLoading):
    # Delay between focusing Detail/DeviceChain (or exiting Hot-Swap) and calling browser.load_item(),
    # so Live's GUI event loop settles focus onto the target track before loading.
    LOAD_SETTLE_SECONDS = 0.08

    def __init__(self, provider=None, config=None, application=None, log=None, defer_loads=False):
        self.config = config
        self.application = application
        self.pad_swap = None
        self.pad_swap_due = None
        self.log = log
        self.defer_loads = defer_loads
        self.roots = {}
        self.provider = provider
        self.stack = []
        self.entries = []
        self.iterator = None
        self.index = 0
        self.due = None
        self.previewing = False
        self.status = ""
        self.openable = {}
        self.reset_loads()
        # Pages: swap_prepare(old) before an old device is deleted, swap_done(old, new, state) after.
        self.swapper = None

    def can_open(self, item):
        """Cached per browser item so the visible rows peek Live's children only once."""
        if item is None:
            return False
        key = id(item)
        cached = self.openable.get(key)
        if cached is None or cached[0] is not item:
            cached = self.openable[key] = (item, has_children(item))
        return cached[1]

    def stop(self):
        self.due = None
        if self.previewing:
            self.previewing = False
            try:
                self.provider().stop_preview()
            except (RuntimeError, AttributeError, TypeError):
                pass

    def start_pad_swap(self,track,pad,inst):
        # Live commits the device selection on the next GUI pass.
        self.pad_swap = (track,pad,inst)
        self.pad_swap_due = time.monotonic()+0.15

    def close(self):
        if self.pad_swap and self.application:
            try:
                _,pad,inst = self.pad_swap
                current = self.provider().hotswap_target
                if self.application().view.browse_mode and (same(current,pad) or same(current,inst)):
                    self.application().view.toggle_browse()
            except LIVE_ERRORS:
                pass
        self.pad_swap_due = None
        self.pad_swap = None
        try:
            self.stop()
        finally:
            self.roots.clear()
            self.stack.clear()
            self.entries.clear()
            self.iterator = None
            self.index = 0
            self.status = ""
            self.openable.clear()

    def browse(self):
        if self.iterator is None:
            if self.stack:
                self.iterator = iter(self.stack[-1][0].iter_children)
            else:
                browser = self.provider()
                if self.config is not None:
                    self.roots = places_roots(self.config())
                categories = ("samples","drums") if self.pad_swap else CATEGORIES
                roots = [getattr(browser, name, None) for name in categories]
                roots = [r for r in roots if r is not None] + list(browser.user_folders) + [browser.user_library]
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

    def _is_midi_only_category(self, browser):
        """True when browsing Live's Sounds, Drums, Instruments or MIDI Effects categories."""
        if not self.stack:
            return False
        root = self.stack[0][0]
        root_uri = str(getattr(root, "uri", "") or "")
        for name in ("sounds", "drums", "instruments", "midi_effects"):
            cat = getattr(browser, name, None)
            if cat is None:
                continue
            if root is cat or (root_uri and root_uri == str(getattr(cat, "uri", "") or "")):
                return True
        return False

    def _selection(self, pages, song):
        item = self.browse()
        track, slot = song.view.selected_track, song.view.highlighted_clip_slot
        device = track.view.selected_device
        path = self.local_file(item) if item and not item.is_folder else None
        sample = path and path.suffix.lower() in (".wav", ".wave", ".aiff", ".aif")
        arranger = bool(getattr(pages, "arranger", False))
        audio_arrange_target = bool(sample and arranger and getattr(track, "has_audio_input", False) and
                                    not track.is_frozen and callable(getattr(track, "create_audio_clip", None)))
        audio_target = bool(sample and not arranger and slot is not None and track.has_audio_input and slot in track.clip_slots and
                            not slot.has_clip and not track.is_frozen)
        browser = self.provider()
        loadable = bool(item and not item.is_folder and getattr(item, "is_loadable", False) and not sample)
        hotswap = self._is_hotswap_active(browser)
        hotswap_blocked = hotswap and self.application is None
        midi_only = self._is_midi_only_category(browser)
        midi_blocked = midi_only and not getattr(track, "has_midi_input", False)
        preset_target = bool(loadable and not track.is_frozen and not hotswap_blocked and not midi_blocked)
        destination = ("audio_arrange" if audio_arrange_target
                       else "audio" if audio_target
                       else "preset" if preset_target
                       else None)
        matches = False
        if self.pad_swap:
            owner,pad,inst = self.pad_swap
            target = getattr(browser,"hotswap_target",None)
            matches = same(owner,track) and (same(target,pad) or same(target,inst))
            sound_file = sample or (loadable and str(item.name).lower().endswith((".wav",".aif",".aiff")))
            destination = "drum" if matches and sound_file and not track.is_frozen else None
        pages.bind(("Browser", str(item.uri) if item else "", track, slot, device, destination))
        return Selection(item, browser, path if sample else None, destination, matches, loadable, midi_blocked, hotswap_blocked)

    def snapshot(self, pages, song, audition=True):
        if self.provider is None:
            return dict(mode="Browser", generation=pages.generation, title="Browser unavailable")
        item, browser, path, destination, matches, loadable, midi_blocked, hotswap_blocked = self._selection(pages, song)
        track, slot = song.view.selected_track, song.view.highlighted_clip_slot
        container = self.can_open(item)
        if audition and self.due is not None and time.monotonic() >= self.due:
            self.due = None
            # Devices and category roots have nothing to audition; presets and samples do.
            if item and not item.is_folder and getattr(item, "is_loadable", False) and not getattr(item, "is_device", False):
                try:
                    browser.preview_item(item)
                    self.previewing = True
                    self.status = "Preview requested"
                except (RuntimeError, AttributeError, TypeError):
                    self.status = "Preview unavailable"
        bank = self.index // 8 * 8
        rows = [dict(label=display_name(e.name)[:40], value="Folder" if self.can_open(e) else "", selected=i+bank == self.index)
                for i,e in enumerate(self.entries[bank:bank+8])]
        if self.pad_swap:
            load = ("Choose sample · "+str(self.pad_swap[1].name) if matches else "Swap target changed · reselect pad")
        elif destination == "audio_arrange":
            from .looping import bar_length
            bar = bar_length(song)
            pos = float(song.loop_start) if getattr(song, "loop", False) else max(0.0, (float(getattr(song, "current_song_time", 0.0) or 0.0) // bar) * bar)
            load = "Loads onto %s at bar %d" % (str(track.name)[:24], int(pos // bar) + 1)
        elif destination == "audio":
            number = list(track.clip_slots).index(slot) + 1
            load = "Loads into an empty audio slot on %s, scene %d" % (str(track.name)[:24], number)
        elif destination == "preset":
            load = "Loads onto " + str(track.name)[:24]
        elif container:
            load = ""
        elif loadable and track.is_frozen:
            load = "Unfreeze %s to load" % str(track.name)[:24]
        elif loadable and midi_blocked:
            load = "Select a MIDI track to load this"
        elif loadable and hotswap_blocked:
            load = "Exit Hot-Swap in Live (Esc) to load"
        elif item is None:
            load = ""
        else:
            load = "Can’t load this onto the selected track"
        soft_labels = ["Places", "Pigments", "Back" if self.stack else "", "Open" if container else "",
                       "", "", "Stop", "Load" if destination else ""]
        location = " › ".join(str(entry.name) for entry, *_ in self.stack[-2:]) if self.stack else "Places"
        return dict(mode="Browser", generation=pages.generation, title=display_name(item.name)[:48] if item else "Empty folder",
                    rows=rows, softKeys=([6, 7] if destination else [6]), softLabels=soft_labels,
                    location=location[:64], softActive=[0],
                    footer=load, preview=self.status or "",
                    localFile=str(path)[:2048] if path else None)

    def apply(self, pages, song, cmd):
        if self.provider is None:
            return False
        selection = self._selection(pages, song)
        item, path, destination = selection.item, selection.path, selection.destination
        if cmd.get("generation") != pages.generation:
            if (cmd.get("action") == "page.soft" and cmd.get("index") == 7) or cmd.get("action") == "page.push":
                self._log("skip %s gen=%r!=%r target=%r" % (
                    cmd.get("action"), cmd.get("generation"), pages.generation, destination))
            return False
        action, delta, i = cmd["action"], cmd.get("delta", 0), cmd.get("index")
        if (action == "page.axis" and cmd.get("tilt") is True and cmd.get("axis") == "horizontal" and
                type(delta) is int and delta):
            # 4-D encoder tilts (not turns): left climbs to the parent folder, right opens folders only.
            action = "page.bank"
        if action == "page.axis" and type(delta) is int:
            self.index = max(0, min(len(self.entries) + 7, self.index + delta))
            self.browse()
            self.selection_changed()
            return True
        if (action == "page.bank" and delta < 0) or (action == "page.soft" and i == 2):
            if not self.stack:
                return False
            _, self.index, self.entries, self.iterator = self.stack.pop()
            self.selection_changed()
            return True
        elif (action in ("page.bank", "page.push") or (action == "page.soft" and i == 3)) and self.can_open(item):
            self.stack.append((item, self.index, self.entries, self.iterator))
            self.index = 0
        elif action == "page.soft" and i == 6:
            self.stop()
            self.status = "Preview stopped"
            return True
        elif (action == "page.soft" and i == 7 or action == "page.push") and item and destination:
            self.stop()
            slot = song.view.highlighted_clip_slot
            if destination == "drum":
                self.provider().load_item(item)
                self.status = "Sent to pad · "+str(item.name)[:24]
                return True
            if destination == "audio_arrange":
                if not path or not path.is_file():
                    self.status = "Sample unavailable"
                    return False
                from .looping import bar_length
                bar = bar_length(song)
                pos = float(song.loop_start) if getattr(song, "loop", False) else max(0.0, (float(getattr(song, "current_song_time", 0.0) or 0.0) // bar) * bar)
                track = song.view.selected_track
                with undo_step(song):
                    created = track.create_audio_clip(str(path), pos)
                if created is not None:
                    try:
                        song.view.detail_clip = created
                    except (AttributeError, RuntimeError, TypeError):
                        pass
                self.status = "Loaded %s at bar %d" % (str(item.name)[:24], int(pos // bar) + 1)
                return True
            if destination == "audio":
                if not path.is_file():
                    self.status = "Sample unavailable"
                    return False
                slot.create_audio_clip(str(path))
                if not slot.has_clip:
                    self.status = "Load unconfirmed"
                    return False
                self.status = "Loaded " + str(item.name)[:32]
                return True
            track = song.view.selected_track
            source = "push" if action == "page.push" else "d8"
            return self._begin_preset_load(song, item, track, source=source)
        elif action == "page.push" and item:
            self.selection_changed()
            return True
        else:
            if action == "page.soft" and i == 7:
                self._log("skip d8 item=%r target=%r" % (getattr(item, "name", None), destination))
            return False
        self.entries = []
        self.iterator = None
        self.selection_changed()
        return True
