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
    # Delay between focusing Detail/DeviceChain (or exiting Hot-Swap) and calling browser.load_item(),
    # so Live's GUI event loop settles focus onto the target track before loading.
    LOAD_SETTLE_SECONDS = 0.08

    def __init__(self, provider=None, config=None, application=None, log=None, defer_loads=False):
        self.config = config
        self.application = application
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
        self.pending_load = None
        self.load_notice = None
        self._notice_seq = 0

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

    def _owner_track(self, obj, song):
        """Walk canonical_parent up from a device/pad/chain to find its owning Track."""
        tracks = list(getattr(song, "tracks", ()) or ()) + list(getattr(song, "return_tracks", ()) or ())
        master = getattr(song, "master_track", None)
        if master is not None:
            tracks.append(master)
        node = obj
        for _ in range(8):
            if node is None:
                break
            try:
                if node in tracks:
                    return node
            except (RuntimeError, TypeError):
                pass
            node = getattr(node, "canonical_parent", None)
        return None

    def _log(self, msg):
        if callable(self.log):
            try:
                self.log("MK3Live browser: " + msg)
            except Exception:
                pass

    def _emit_notice(self, text):
        self.status = text
        self._notice_seq += 1
        self.load_notice = dict(id=self._notice_seq, text=text)

    def _is_hotswap_active(self, browser):
        if getattr(browser, "hotswap_target", None) is not None:
            return True
        if self.application is not None:
            try:
                app_view = getattr(self.application(), "view", None)
                if getattr(app_view, "browse_mode", False):
                    return True
            except (AttributeError, RuntimeError, TypeError):
                pass
        return False

    def _exit_hotswap(self, browser, song, track):
        """Clear Live's read-only hotswap_target / browse_mode without leaving selection on another track."""
        if not self._is_hotswap_active(browser):
            return True
        if self.application is None:
            return False
        app_view = getattr(self.application(), "view", None)
        toggle = getattr(app_view, "toggle_browse", None)
        if not callable(toggle):
            return False
        target = getattr(browser, "hotswap_target", None)
        try:
            toggle()
        except (AttributeError, RuntimeError, TypeError):
            pass
        if not self._is_hotswap_active(browser):
            return True
        # Hot-Swap can belong to a device on another track (e.g. Track A while empty Track B is selected).
        # Temporarily focus the hot-swap target to exit Hot-Swap, then restore `track`.
        owner = self._owner_track(target, song) if target is not None else None
        if owner is not None:
            try:
                song.view.selected_track = owner
                select_dev = getattr(song.view, "select_device", None)
                if callable(select_dev):
                    try:
                        select_dev(target)
                    except (AttributeError, RuntimeError, TypeError):
                        pass
                toggle()
            except (AttributeError, RuntimeError, TypeError):
                pass
            finally:
                try:
                    song.view.selected_track = track
                except (AttributeError, RuntimeError, TypeError):
                    pass
        return not self._is_hotswap_active(browser)

    def _focus_track_for_load(self, song, track):
        """Re-assert track, slot, and Device Chain focus so Live's load_item lands on `track`."""
        try:
            song.view.selected_track = track
        except (AttributeError, RuntimeError, TypeError):
            pass
        try:
            scenes = list(getattr(song, "scenes", ()) or ())
            scene = getattr(song.view, "selected_scene", None)
            slots = getattr(track, "clip_slots", ()) or ()
            if scene in scenes:
                scene_idx = scenes.index(scene)
                if scene_idx < len(slots):
                    song.view.highlighted_clip_slot = slots[scene_idx]
        except (AttributeError, IndexError, RuntimeError, TypeError, ValueError):
            pass
        if self.application is not None:
            app_view = getattr(self.application(), "view", None)
            for method in ("show_view", "focus_view"):
                fn = getattr(app_view, method, None)
                if callable(fn):
                    try:
                        fn("Detail/DeviceChain")
                    except (AttributeError, RuntimeError, TypeError):
                        pass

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

    @staticmethod
    def _other_track_devices(song, track):
        out = []
        for other in getattr(song, "tracks", ()) or ():
            if other == track:
                continue
            try:
                out.append((other, tuple(getattr(other, "devices", ()) or ())))
            except (AttributeError, RuntimeError, TypeError):
                continue
        return out

    @staticmethod
    def _misdirected_track(snapshots):
        for other, before in snapshots:
            try:
                if tuple(getattr(other, "devices", ()) or ()) != before:
                    return other
            except (AttributeError, RuntimeError, TypeError):
                continue
        return None

    def _view_diag(self, browser, song):
        app_view = getattr(self.application(), "view", None) if self.application is not None else None
        is_vis = getattr(app_view, "is_view_visible", None)
        dc = is_vis("Detail/DeviceChain") if callable(is_vis) else "?"
        cl = is_vis("Detail/Clip") if callable(is_vis) else "?"
        bm = getattr(app_view, "browse_mode", "?") if app_view is not None else "?"
        hs = getattr(browser, "hotswap_target", None)
        hs_name = getattr(hs, "name", type(hs).__name__) if hs is not None else None
        sel = getattr(getattr(song, "view", None), "selected_track", None)
        return "sel=%r hs=%r bm=%r devChain=%r clipView=%r" % (getattr(sel, "name", None), hs_name, bm, dc, cl)

    def _finish_preset_load(self, song, item, track, *, replace_pigments=False, source="browser"):
        browser = self.provider()
        track_name = str(getattr(track, "name", "") or "")
        short_track = track_name[:20]
        if getattr(song.view, "selected_track", None) != track:
            self._log("cancel %s: selected_track moved away from %r (%s)" % (source, track_name, self._view_diag(browser, song)))
            self._emit_notice("Track changed · load cancelled")
            return False
        if not self._exit_hotswap(browser, song, track):
            self._log("abort %s: hotswap still active (%s)" % (source, self._view_diag(browser, song)))
            self._emit_notice("Exit Hot-Swap in Live (Esc) before loading")
            return False
        self._focus_track_for_load(song, track)
        track_devices = list(getattr(track, "devices", ()) or ())
        before = tuple(track_devices)
        other_before = self._other_track_devices(song, track)
        existing_idx = None
        if replace_pigments:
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
            browser.load_item(item)
        finally:
            if undo_started:
                end_undo()
        after = tuple(getattr(track, "devices", ()) or ())
        misdirected = self._misdirected_track(other_before)
        self._log("exec %s item=%r target=%r devLen=%d->%d misdirected=%r (%s)" % (
            source, getattr(item, "name", ""), track_name, len(before), len(after),
            getattr(misdirected, "name", None), self._view_diag(browser, song)))
        if misdirected is not None:
            other_name = str(getattr(misdirected, "name", "") or "another track")[:16]
            self._emit_notice("Live loaded onto %s instead of %s" % (other_name, short_track or "selected track"))
            return False
        if not replace_pigments and after == before:
            self._emit_notice("Load sent. Check %s in Live." % (short_track or "the track"))
            return True
        preset_name = str(item.name)[:24]
        self._emit_notice(("Loaded %s → %s" % (preset_name, short_track)) if short_track else ("Loaded " + preset_name))
        return True

    def _begin_preset_load(self, song, item, track, *, replace_pigments=False, source="browser"):
        browser = self.provider()
        self.pending_load = None
        self._log("begin %s item=%r target=%r (%s)" % (
            source, getattr(item, "name", ""), getattr(track, "name", ""), self._view_diag(browser, song)))
        if not self._exit_hotswap(browser, song, track):
            self.status = "Exit Hot-Swap in Live (Esc) before loading"
            return False
        self._focus_track_for_load(song, track)
        if self.defer_loads and self.application is not None:
            self.pending_load = dict(
                ready_at=time.monotonic() + self.LOAD_SETTLE_SECONDS,
                item=item,
                track=track,
                replace_pigments=replace_pigments,
                source=source,
            )
            short_track = str(getattr(track, "name", "") or "")[:20]
            preset_name = str(item.name)[:24]
            self.status = ("Loading %s → %s…" % (preset_name, short_track)) if short_track else ("Loading " + preset_name + "…")
            return True
        return self._finish_preset_load(song, item, track, replace_pigments=replace_pigments, source=source)

    def tick_pending_load(self, song):
        """Complete a deferred focus->load once Live's GUI loop has settled focus onto the target track."""
        pending = self.pending_load
        if pending is None or time.monotonic() < pending["ready_at"]:
            return False
        self.pending_load = None
        try:
            self._finish_preset_load(song, pending["item"], pending["track"],
                                     replace_pigments=pending["replace_pigments"],
                                     source=pending["source"])
        except (AttributeError, IndexError, RuntimeError, TypeError, ValueError) as err:
            self._log("deferred load error: %r" % err)
            self._emit_notice("Couldn't load the preset")
        return True

    def load_user_library_path(self, rel_parts, song, target_track=None):
        """Walk browser.user_library by relative path segments and load the target .adg/.adv preset."""
        self.status = ""
        if self.provider is None or not rel_parts:
            return False
        track = song.view.selected_track
        track_name = str(getattr(track, "name", "") or "")
        if target_track and track_name != target_track:
            self.status = "Track changed · load cancelled"
            return False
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
        return self._begin_preset_load(song, node, track, replace_pigments=True, source="pigments")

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
        browser = self.provider()
        loadable = bool(item and not item.is_folder and getattr(item, "is_loadable", False) and not sample)
        hotswap = self._is_hotswap_active(browser)
        hotswap_blocked = hotswap and self.application is None
        midi_only = self._is_midi_only_category(browser)
        midi_blocked = midi_only and not getattr(track, "has_midi_input", False)
        preset_target = bool(loadable and not track.is_frozen and not hotswap_blocked and not midi_blocked)
        self.target = "audio" if audio_target else "preset" if preset_target else None
        pages.bind(("Browser", str(item.uri) if item else "", track, slot, device, self.target))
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
        elif loadable and midi_blocked:
            load = "Select a MIDI track to load this"
        elif loadable and hotswap_blocked:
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
        elif (action == "page.soft" and i == 7 or action == "page.push") and item and self.target:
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
                self.status = "Loaded " + str(item.name)[:32]
                return True
            track = song.view.selected_track
            source = "push" if action == "page.push" else "d8"
            return self._begin_preset_load(song, item, track, replace_pigments=False, source=source)
        elif action == "page.push" and item:
            self.selection_changed()
            return True
        else:
            return False
        self.entries = []
        self.iterator = None
        self.selection_changed()
        return True
