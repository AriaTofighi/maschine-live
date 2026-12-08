"""Pigments sound design, Live side: device identity, index-only banks, bulk read/write and Rack rebuilds.

The host owns every label and layout; this module only publishes ids, parameter names and normalised
values, and drives the parameter indices the host asks for. All Live object references belong to the
control-surface thread, and any of them can be invalidated between two calls (see c2bbcd9), so every
comparison and attribute read here tolerates a stale object.
"""
import hashlib
import json
import math
import re
import time

from .banks import is_pigments_device, param_norm
from .devices import LIVE_ERRORS

PAD_PAGES = ("Drum", "Keys", "Chords")
SCOPES = ("device", "sound")
MAX_NAMES = 128        # Live shows at most 128 configured parameters per plug-in.
MAX_NAME_CHARS = 32
MAX_BANK = 8
MAX_CHUNK = 128
IN_FLIGHT_SECONDS = 20.0
# `Pigments · 3fa2c19e0b4d`: the host's PigmentsID.parse matches the trailing 12 hex digits.
ID_PATTERN = re.compile(r"(?<![0-9A-Fa-f])([0-9A-Fa-f]{12})\s*$")


def parse_chain_id(name):
    match = ID_PATTERN.search(str(name or ""))
    return match.group(1).lower() if match else None


def same(a, b):
    """Live wrappers compare by the object they stand for; a deleted one raises instead of answering."""
    if a is None or b is None:
        return a is b
    try:
        return a is b or bool(a == b)
    except LIVE_ERRORS:
        return False


def name_of(obj, limit=64):
    try:
        return str(getattr(obj, "name", "") or "")[:limit]
    except LIVE_ERRORS:
        return ""


def _contains(devices, device):
    return any(same(device, other) for other in devices)


def outermost(device, track):
    """The device in `track.devices` that is `device` or holds it."""
    try:
        devices = list(getattr(track, "devices", ()) or ())
    except LIVE_ERRORS:
        return None
    node = device
    for _ in range(8):
        if node is None:
            return None
        if _contains(devices, node):
            return node
        node = getattr(node, "canonical_parent", None)
    return None


def position_of(loc):
    """Index of the Pigments' top-level device on its track, or -1: tells two copies of one preset apart."""
    if loc is None or loc.track is None or loc.top is None:
        return -1
    try:
        for i, device in enumerate(getattr(loc.track, "devices", ()) or ()):
            if same(device, loc.top):
                return i
    except LIVE_ERRORS:
        pass
    return -1


class Located:
    """The inner Pigments of a focused device, with the chain and Rack that carry it."""
    __slots__ = ("pigments", "chain", "rack", "track", "top", "nested")

    def __init__(self, pigments, chain=None, rack=None, track=None, top=None, nested=False):
        self.pigments, self.chain, self.rack, self.track, self.top, self.nested = pigments, chain, rack, track, top, nested

    @property
    def id(self):
        return parse_chain_id(name_of(self.chain)) if self.chain is not None else None


def locate(device, song=None, track=None):
    """Find the inner Pigments of `device` (a Rack that holds one, or a Pigments plug-in), or None.

    With a Song it also resolves the owning track, the top-level device on it, and `nested`: the Pigments
    sits somewhere other than directly in the single chain of a Rack that is itself on the track.
    """
    if device is None:
        return None
    try:
        chain = rack = None
        if getattr(device, "can_have_chains", False):
            pigments = None
            for candidate in getattr(device, "chains", ()) or ():
                for child in getattr(candidate, "devices", ()) or ():
                    if is_pigments_device(child):
                        pigments, chain = child, candidate
                        break
                if pigments is not None:
                    break
            if pigments is None:
                return None
            rack = device
        elif is_pigments_device(device):
            pigments = device
        else:
            return None
        if song is None and track is None:
            return Located(pigments, chain, rack)
        tracks = [track] if track is not None else (
            list(getattr(song, "tracks", ())) + list(getattr(song, "return_tracks", ())) + [getattr(song, "master_track", None)])
        top = None
        parents = []
        node = pigments
        for _ in range(8):
            if node is None:
                break
            parent = getattr(node, "canonical_parent", None)
            owner = next((t for t in tracks if t is not None and same(parent, t)), None)
            if owner is not None:
                track = owner
                if _contains(getattr(owner, "devices", ()), node):
                    top = node
                break
            parents.append(parent)
            node = parent
        if rack is None and top is not None and not same(top, pigments) and len(parents) >= 2:
            chain, rack = parents[:2]
        nested = False
        if rack is not None:
            chains = list(getattr(rack, "chains", ()) or ())
            inner = list(getattr(chain, "devices", ()) or ()) if chain is not None else []
            nested = top is None or not same(top, rack) or len(chains) != 1 or len(inner) != 1
        elif top is None or not same(top, pigments):
            nested = True
        return Located(pigments, chain, rack, track, top, nested)
    except LIVE_ERRORS:
        return None


def pick_replacement(track, replace_id=None, prefer=None):
    """The one top-level device on `track` a Pigments load should replace, or None to just add the load.

    By chain-name id when given, else the device the user is on (`prefer`, then the track's selected
    device), else the only Pigments on the track. Never "the first one that looks like Pigments".
    """
    try:
        found = []
        for device in list(getattr(track, "devices", ()) or ()):
            loc = locate(device, track=track)
            if loc is not None:
                found.append((device, loc))
    except LIVE_ERRORS:
        return None
    if replace_id:
        wanted = str(replace_id).lower()
        matches = [device for device, loc in found if loc.id == wanted]
        if len(matches) > 1:
            return next((d for d in matches if same(d, outermost(prefer, track))), None) if prefer is not None else None
        return matches[0] if matches else None
    for hint in (prefer, getattr(getattr(track, "view", None), "selected_device", None)):
        top = outermost(hint, track) if hint is not None else None
        if top is not None and any(same(top, device) for device, _ in found):
            return top
    return found[0][0] if len(found) == 1 else None


class Bank:
    """Knobs of one scope drive these parameter indices of one Pigments."""

    def __init__(self, scope, indices, title, pigments):
        self.scope, self.title, self.pigments = scope, title, pigments
        self.known_layout = None
        self.indices = (list(indices) + [None] * MAX_BANK)[:MAX_BANK]
        self.cache = None

    def banks(self):
        count = len(self.pigments.parameters)
        if self.cache is not None and self.cache[0] == count:
            return self.cache[1]    # Rebuilt when the parameter list changes (PigmentsControl.invalidate).
        params = list(self.pigments.parameters)
        row = [params[i] if i is not None and 1 <= i < len(params) else None for i in self.indices]
        banks = [(self.title, row)]
        self.cache = (count, banks)
        return banks


class PigmentsControl:
    def __init__(self):
        self.bank = None
        self.read_state = None
        self.rebuild_state = None
        self.inflight = None
        self.cache = None
        self.miss = None    # The last focused device that held no Pigments, so plug-in scans aren't repeated.

    # -- state ---------------------------------------------------------------------------------

    def reset(self):
        self.bank = self.read_state = self.rebuild_state = self.inflight = self.cache = self.miss = None

    def invalidate(self):
        """A device or its parameter list changed: forget every cached parameter object."""
        self.cache = self.miss = None
        if self.bank is not None:
            self.bank.cache = None

    def after_swap(self):
        self.bank = self.read_state = self.cache = self.miss = None

    def focus(self, song, pages, reference=None, scope=None):
        """(scope, device) the host is editing: the Device page's device, or the pads' sound device."""
        mode = pages.mode
        if scope is None:
            scope = "sound" if mode in PAD_PAGES else "device" if mode == "Device" else None
        if scope == "sound":
            pad_mode = mode if mode in PAD_PAGES else pages.pad_mode if pages.pad_mode in PAD_PAGES else "Keys"
            return scope, pages.sound.target(song, pad_mode, reference)[1]
        if scope == "device":
            return scope, pages.device(song)
        return None, None

    def snapshot(self, song, pages, reference=None, refresh=False):
        """The `pigments` state field, or None when no Pigments is in focus."""
        scope, device = self.focus(song, pages, reference)
        if device is None:
            return None
        if not refresh and self.miss is not None and same(self.miss, device):
            return None
        loc = locate(device, song)
        if loc is None:
            self.miss = device
            return None
        self.miss = None
        count = len(loc.pigments.parameters)
        key = (loc.pigments, count)
        try:
            fresh = self.cache is not None and self.cache[0] == key and not refresh
        except LIVE_ERRORS:
            fresh = False
        if not fresh:
            params = list(loc.pigments.parameters)
            names = [name_of(p, MAX_NAME_CHARS) for p in params[1:1 + MAX_NAMES]]
            automated = any(int(getattr(p, "automation_state", 0) or 0) != 0 for p in params)
            layout = hashlib.sha256(json.dumps(names, ensure_ascii=True).encode("ascii")).hexdigest()[:24]
            self.cache = (key, names, automated, layout)
        _, names, automated, layout = self.cache
        known = (loc.id and self.bank is not None and same(self.bank.pigments, loc.pigments)
                 and self.bank.known_layout == layout)
        return dict(
            id=loc.id, chain=name_of(loc.chain), rack=name_of(loc.rack), track=name_of(loc.track),
            locked=scope == "device" and pages.locked_device is not None, nested=bool(loc.nested),
            count=count, names=[] if known else names, layout=layout, automated=automated, scope=scope, position=position_of(loc))

    # -- banks ---------------------------------------------------------------------------------

    def banks_for(self, device, scope):
        """`[(title, params)]` while a bank is bound to this scope's Pigments, else None (normal banks)."""
        bank = self.bank
        if bank is None or bank.scope != scope or device is None:
            return None
        loc = locate(device)
        if loc is None or not same(loc.pigments, bank.pigments):
            self.bank = None    # The device changed under the bank: its indices mean nothing now.
            return None
        try:
            return bank.banks()
        except LIVE_ERRORS:
            self.bank = None
            return None

    # -- commands ------------------------------------------------------------------------------

    def apply(self, cmd, song, pages, reference=None):
        """(ok, message) for a `pigments.*` command."""
        action = cmd.get("action")
        if action == "pigments.bank":
            return self._bind(cmd, song, pages, reference)
        if action == "pigments.read":
            return self._read(cmd, song, pages, reference)
        if action == "pigments.set":
            return self._set(cmd, song, pages, reference)
        if action == "pigments.rebuild":
            return self._rebuild(cmd, song, pages, reference)
        if action == "pigments.rename":
            return self._rename(cmd, song, pages, reference)
        return False, ""

    def _bind(self, cmd, song, pages, reference):
        scope, indices = cmd.get("scope"), cmd.get("indices")
        title = cmd.get("title")
        if scope not in SCOPES or not isinstance(indices, list) or len(indices) > MAX_BANK:
            return False, "Bad Pigments bank"
        if not all(i is None or type(i) is int for i in indices):
            return False, "Bad Pigments bank"
        self.bank = None
        pages.bank_cache = pages.sound.bank_cache = None
        if not indices:
            return True, ""
        _, device = self.focus(song, pages, reference, scope)
        loc = locate(device, song)
        if loc is None:
            return False, "No Pigments here"
        title = str(title)[:14] if isinstance(title, str) and title else "Pigments"
        self.bank = Bank(scope, indices, title, loc.pigments)
        self.bank.known_layout = cmd.get("knownLayout")
        pages.device_bank = pages.sound.bank = 0
        return True, ""

    def _target(self, song, pages, reference, cmd=None):
        """The Pigments a read or write goes to: the one in focus. A bank bound to another Pigments (the focus moved to a
        new device before the host re-sent its bank) is dropped, so values never cross devices. When the host names the
        device (`deviceId`), a Pigments with another id is refused."""
        device = self.focus(song, pages, reference)[1] or pages.device(song)
        loc = locate(device, song)
        if loc is None:
            target = None
            if self.bank is not None:
                try:
                    _ = self.bank.pigments.parameters
                    target = self.bank.pigments
                except LIVE_ERRORS:
                    self.bank = None
            if target is None:
                return None
            loc = locate(target, song)
            if loc is None:
                return None
        elif self.bank is not None and not same(self.bank.pigments, loc.pigments):
            self.bank = None
            pages.bank_cache = pages.sound.bank_cache = None
        wanted = cmd.get("deviceId") if isinstance(cmd, dict) else None
        if isinstance(wanted, str) and wanted and loc.id != wanted:
            return None
        return loc.pigments

    def _read(self, cmd, song, pages, reference):
        token, start, count = cmd.get("token"), cmd.get("start"), cmd.get("count")
        if any(type(v) is not int for v in (token, start, count)) or start < 0 or count < 0:
            return False, "Bad Pigments read"
        pigments = self._target(song, pages, reference, cmd)
        if pigments is None:
            return False, "No Pigments here"
        params = list(pigments.parameters)[start:start + min(count, MAX_CHUNK)]
        self.read_state = dict(token=token, start=start, values=[round(param_norm(p), 6) for p in params])
        return True, ""

    def _set(self, cmd, song, pages, reference):
        values = cmd.get("values")
        if not isinstance(values, list) or len(values) > MAX_CHUNK:
            return False, "Bad Pigments write"
        pigments = self._target(song, pages, reference, cmd)
        if pigments is None:
            return False, "No Pigments here"
        params = list(pigments.parameters)
        applied = 0
        # A snapshot recall or VARIATION writes many parameters at once: one Undo step for the lot.
        begin_undo = getattr(song, "begin_undo_step", None) if len(values) > 1 else None
        end_undo = getattr(song, "end_undo_step", None) if len(values) > 1 else None
        grouped = callable(begin_undo) and callable(end_undo)
        if grouped:
            begin_undo()
        try:
            applied = self._write(params, values)
        finally:
            if grouped:
                end_undo()
        return applied > 0 or not values, ""

    @staticmethod
    def _write(params, values):
        applied = 0
        for entry in values:
            if not isinstance(entry, (list, tuple)) or len(entry) != 2:
                continue
            index, norm = entry
            if type(index) is not int or not 1 <= index < len(params):
                continue    # Index 0 is Device On, which has its own command.
            if isinstance(norm, bool) or not isinstance(norm, (int, float)) or not math.isfinite(norm):
                continue
            param = params[index]
            try:
                if not getattr(param, "is_enabled", True):
                    continue
                raw = param.min + max(0.0, min(1.0, float(norm))) * (param.max - param.min)
                param.value = float(round(raw)) if getattr(param, "is_quantized", False) else raw
                applied += 1
            except LIVE_ERRORS:
                continue
        return applied

    def _rename(self, cmd, song, pages, reference):
        name = cmd.get("name")
        if not isinstance(name, str) or not name.strip():
            return False, "Bad name"
        _, device = self.focus(song, pages, reference, "sound" if pages.mode in PAD_PAGES else "device")
        loc = locate(device, song)
        target = loc.top if loc is not None and loc.top is not None else loc.rack if loc is not None else None
        if target is None:
            return False, "No Pigments here"
        try:
            target.name = name.strip()[:64]
        except LIVE_ERRORS:
            return False, "Live won't rename this device"
        return True, ""

    # -- rebuild -------------------------------------------------------------------------------

    def busy(self, pages):
        if self.inflight is None:
            return False
        if pages.places.pending_load is None and time.monotonic() - self.inflight["started"] > IN_FLIGHT_SECONDS:
            self.inflight = None    # The load never reported back; don't lock rebuilds out forever.
            return False
        return True

    def _candidates(self, song):
        found = []
        for track in list(getattr(song, "tracks", ()) or ()):
            try:
                devices = list(getattr(track, "devices", ()) or ())
            except LIVE_ERRORS:
                continue
            for device in devices:
                loc = locate(device, song, track=track)
                if loc is not None:
                    found.append(loc)
        return found

    def _rebuild_target(self, song, pages, reference, replace_id):
        """(Located, None) for the Pigments to rebuild, else (None, why)."""
        focused = locate(self.focus(song, pages, reference, None)[1] or pages.device(song), song)
        if replace_id:
            wanted = replace_id.lower()
            matches = [loc for loc in self._candidates(song) if loc.id == wanted]
            if not matches:
                return None, "That Pigments isn't in the Set any more"
            if len(matches) > 1:
                selected = getattr(song.view, "selected_track", None)
                narrowed = [m for m in matches if focused is not None and same(m.pigments, focused.pigments)] or \
                           [m for m in matches if same(m.track, selected)]
                if len(narrowed) != 1:
                    return None, "Several devices share this Pigments state · focus one"
                matches = narrowed
            loc = matches[0]
        else:
            loc = focused
            if loc is None:
                return None, "Focus a Pigments first"
        if loc.nested:
            return None, "This Pigments is inside your own Rack · rebuild skipped"
        if loc.track is None or loc.top is None:
            return None, "Can't find where this Pigments is"
        if not getattr(loc.track, "has_midi_input", False) or getattr(loc.track, "is_frozen", False):
            return None, "Select an unfrozen MIDI track"
        return loc, None

    def _rebuild(self, cmd, song, pages, reference):
        token, parts, replace_id, rack_name = cmd.get("token"), cmd.get("parts"), cmd.get("replaceId"), cmd.get("rackName")
        if (type(token) is not int or not isinstance(parts, list) or not parts or
                not all(isinstance(p, str) and p for p in parts) or
                (replace_id is not None and not isinstance(replace_id, str)) or not isinstance(rack_name, str)):
            return False, "Bad Pigments rebuild"
        places = pages.places
        if self.busy(pages):
            return False, "A rebuild is already running"
        if places.pending_load is not None:
            return False, "Another load is still running"
        loc, why = self._rebuild_target(song, pages, reference, replace_id or None)
        if loc is None:
            return False, why
        item = places.user_library_item(parts)
        if item is None:
            return False, places.status or "Couldn't find the rebuilt preset"
        selected = getattr(song.view, "selected_track", None)
        temporary = not same(selected, loc.track)
        spec = dict(device=loc.top, rack_name=rack_name.strip()[:64], verb="Rebuilt", on_done=self._done(token),
                    restore_track=selected if temporary else None,
                    restore_slot=getattr(song.view, "highlighted_clip_slot", None) if temporary else None)
        self.inflight = dict(token=token, started=time.monotonic())
        self.rebuild_state = dict(token=token, status="pending", message="")
        places.stop()
        try:
            ok = places.begin_replacement(song, item, loc.track, spec)
        except Exception:
            places.complete(spec, False, "Couldn't rebuild the Pigments")
            return False, "Couldn't rebuild the Pigments"
        if not ok:
            places.complete(spec, False, places.status or "Couldn't rebuild the Pigments")
            return False, places.status or "Couldn't rebuild the Pigments"
        return True, places.status or "Rebuilding…"

    def _done(self, token):
        def done(ok, message, new=None):
            if self.inflight is not None and self.inflight.get("token") == token:
                self.inflight = None
            self.rebuild_state = dict(token=token, status="done" if ok else "failed", message=str(message or "")[:96])
        return done
