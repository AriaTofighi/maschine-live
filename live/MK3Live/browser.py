from itertools import islice
from pathlib import Path
from urllib.parse import unquote, urlparse
import time
import xml.etree.ElementTree as ET

# A freshly written preset that Live's browser hasn't picked up yet. The host retries the load.
NOT_INDEXED = "Waiting for Live to index the preset"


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


class Places:
    def __init__(self, provider=None, config=None, application=None):
        self.config = config
        self.application = application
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
            self.openable.clear()

    def load_user_library_path(self, rel_parts, song):
        """Walk browser.user_library by relative path segments and load the target .adg/.adv preset."""
        self.status = ""
        if self.provider is None or not rel_parts:
            return False
        track = song.view.selected_track
        if not getattr(track, "has_midi_input", False) or getattr(track, "is_frozen", False):
            self.status = "Select an unfrozen MIDI track"
            return False
        browser = self.provider()
        node = getattr(browser, "user_library", None)
        if node is None:
            return False
        for part in rel_parts:
            found = None
            target_lower = str(part).lower()
            for child in getattr(node, "iter_children", ()) or ():
                if str(child.name).lower() == target_lower:
                    found = child
                    break
            if found is None:
                self.status = NOT_INDEXED
                return False
            node = found
        if not getattr(node, "is_loadable", False):
            return False
        self.stop()
        # browser.hotswap_target is read-only in Live: if Hot-Swap is stuck on another track/device,
        # exit Hot-Swap cleanly via toggle_browse() instead of silently overwriting the wrong track.
        if getattr(browser, "hotswap_target", None) is not None:
            if self.application is not None:
                try:
                    self.application().view.toggle_browse()
                except (AttributeError, RuntimeError, TypeError):
                    pass
            if getattr(browser, "hotswap_target", None) is not None:
                self.status = "Exit Hot-Swap in Live (Esc) before loading"
                return False
        # Re-assert track and device-chain focus so Live loads onto the selected track.
        try:
            song.view.selected_track = track
        except (AttributeError, RuntimeError, TypeError):
            pass
        if self.application is not None:
            try:
                self.application().view.focus_view("Detail/DeviceChain")
            except (AttributeError, RuntimeError, TypeError):
                pass
        # If the selected track already has a Pigments Rack/device, replace it cleanly in one undo step.
        track_devices = list(getattr(track, "devices", ()) or ())
        existing_idx = None
        for idx, dev in enumerate(track_devices):
            dname = str(getattr(dev, "name", "") or "").lower()
            if "pigments" in dname or (getattr(dev, "can_have_chains", False) and any(
                "pigments" in str(getattr(c, "name", "") or "").lower()
                for chain in (getattr(dev, "chains", ()) or ())
                for c in (getattr(chain, "devices", ()) or ())
            )):
                existing_idx = idx
                break
        begin_undo = getattr(song, "begin_undo_step", None)
        end_undo = getattr(song, "end_undo_step", None)
        undo_started = False
        if existing_idx is not None and callable(begin_undo) and callable(end_undo):
            begin_undo()
            undo_started = True
        try:
            if existing_idx is not None and hasattr(track, "delete_device"):
                try:
                    track.delete_device(existing_idx)
                except (AttributeError, IndexError, RuntimeError, TypeError):
                    pass
            browser.load_item(node)
        finally:
            if undo_started:
                end_undo()
        track_name = str(getattr(track, "name", "") or "")[:20]
        preset_name = str(node.name)[:24]
        self.status = ("Loaded %s → %s" % (preset_name, track_name)) if track_name else ("Loaded " + preset_name)
        return True

    def browse(self):
        if self.iterator is None:
            if self.stack:
                self.iterator = iter(self.stack[-1][0].iter_children)
            else:
                browser = self.provider()
                if self.config is not None:
                    self.roots = places_roots(self.config())
                roots = [getattr(browser, name, None) for name in CATEGORIES]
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

    def snapshot(self, pages, song, audition=True):
        if self.provider is None:
            return dict(mode="Browser", generation=pages.generation, title="Browser unavailable")
        item = self.browse()
        track, slot = song.view.selected_track, song.view.highlighted_clip_slot
        device = track.view.selected_device
        container = self.can_open(item)
        path = self.local_file(item) if item and not item.is_folder else None
        sample = path and path.suffix.lower() in (".wav", ".wave", ".aiff", ".aif")
        audio_target = bool(sample and slot is not None and track.has_audio_input and slot in track.clip_slots and
                            not slot.has_clip and not track.is_frozen)
        loadable = bool(item and not item.is_folder and getattr(item, "is_loadable", False) and not sample)
        hotswap = getattr(self.provider(), "hotswap_target", None) is not None
        preset_target = bool(loadable and not track.is_frozen and not hotswap)
        self.target = "audio" if audio_target else "preset" if preset_target else None
        pages.bind(("Browser", str(item.uri) if item else "", track, slot, device, self.target))
        if audition and self.due is not None and time.monotonic() >= self.due:
            self.due = None
            # Devices and category roots have nothing to audition; presets and samples do.
            if item and not item.is_folder and getattr(item, "is_loadable", False) and not getattr(item, "is_device", False):
                try:
                    self.provider().preview_item(item)
                    self.previewing = True
                    self.status = "Preview requested"
                except (RuntimeError, AttributeError, TypeError):
                    self.status = "Preview unavailable"
        bank = self.index // 8 * 8
        rows = [dict(label=str(e.name)[:40], value="Folder" if self.can_open(e) else "", selected=i+bank == self.index)
                for i,e in enumerate(self.entries[bank:bank+8])]
        if audio_target:
            number = list(track.clip_slots).index(slot) + 1
            load = "Loads into an empty audio slot on %s, scene %d" % (str(track.name)[:24], number)
        elif preset_target:
            load = "Loads onto " + str(track.name)[:24]
            if container:
                load += " · push to see presets"
        elif container:
            load = "Push the 4-D encoder or press Open to browse"
        elif loadable and track.is_frozen:
            load = "Unfreeze %s to load" % str(track.name)[:24]
        elif loadable and hotswap:
            load = "Exit Hot-Swap in Live (Esc) to load"
        elif item is None:
            load = ""
        else:
            load = "Can’t load this onto the selected track"
        soft_labels = ["Places", "Pigments", "Back" if self.stack else "", "Open" if container else "",
                       "", "", "Stop", "Load" if self.target else ""]
        location = " › ".join(str(entry.name) for entry, *_ in self.stack[-2:]) if self.stack else "Places"
        return dict(mode="Browser", generation=pages.generation, title=str(item.name)[:48] if item else "Empty folder",
                    rows=rows, softKeys=([6, 7] if self.target else [6]), softLabels=soft_labels,
                    location=location[:64], softActive=[0],
                    footer=load, preview=self.status or "",
                    localFile=str(path)[:2048] if sample else None)

    def apply(self, pages, song, cmd):
        self.snapshot(pages, song, audition=False)
        if self.provider is None or cmd.get("generation") != pages.generation:
            return False
        action, delta, i = cmd["action"], cmd.get("delta", 0), cmd.get("index")
        item = self.browse()
        if (action == "page.axis" and cmd.get("tilt") is True and cmd.get("axis") == "horizontal" and
                type(delta) is int and delta):
            # 4-D encoder tilts (not turns): left climbs to the parent folder, right acts like pushing it.
            action = "page.bank" if delta < 0 else "page.push"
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
                    self.status = "Load sent. Check the track in Live."
                    return True
            self.status = "Loaded " + str(item.name)[:32]
            return True
        else:
            return False
        self.entries = []
        self.iterator = None
        self.selection_changed()
        return True
