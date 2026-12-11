"""Live's native synths, Live side: identity, index-only banks, watched values, properties, Wavetable's modulation
matrix, bulk read/write, a fresh device from Live's browser, and a debug dump.

The host owns every layout and label. This module publishes each synth's class, its parameter names (only until the
host knows that layout), the values of the few parameters the host watches, its LOM properties and their choices, and
Wavetable's matrix, and it drives the parameter indices the host asks for. Unlike Pigments nothing is ever rebuilt:
every edit goes straight to the device and into Live's Undo history.

Host -> Live lines are capped at 8,192 bytes (connection.py), so commands carry indices, never names.
"""
import hashlib
import json
import os
import time

from .devices import LIVE_ERRORS
from .param_io import grouped, is_number, name_of, norm_of, raw_of, same, text_of, write

PAD_PAGES = ("Drum", "Keys", "Chords")
SCOPES = ("device", "sound")
MAX_BANK = 8
MAX_WATCH = 48
MAX_CHUNK = 128
MAX_SET = 192
MAX_ITEMS = 160
IN_FLIGHT_SECONDS = 20.0

# class_name -> the name Live's browser and the host use.
SUPPORTED = {
    "InstrumentVector": "Wavetable",
    "Drift": "Drift",
    "InstrumentMeld": "Meld",
    "Operator": "Operator",
    "UltraAnalog": "Analog",
    "Collision": "Collision",
    "StringStudio": "Tension",
    "LoungeLizard": "Electric",
    "OriginalSimpler": "Simpler",
    "DrumCell": "Drum Sampler",
}

# LOM properties that aren't parameters: (property, its list of choices or None, labels when Live has no list).
# Each is optional: a property this Live version lacks is simply left out.
PROPS = {
    "InstrumentVector": (
        ("filter_routing", None, ("Serial", "Parallel", "Split")),
        ("mono_poly", None, ("Mono", "Poly")),
        ("poly_voices", None, ("2", "3", "4", "5", "6", "7", "8")),
        ("unison_voice_count", None, ("2", "3", "4", "5", "6", "7", "8")),
        ("oscillator_1_effect_mode", None, ("None", "FM", "Classic", "Modern")),
        ("oscillator_2_effect_mode", None, ("None", "FM", "Classic", "Modern")),
    ),
    "Drift": (
        ("voice_mode_index", "voice_mode_list", None),
        ("voice_count_index", "voice_count_list", None),
        ("mod_matrix_filter_source_1_index", "mod_matrix_filter_source_1_list", None),
        ("mod_matrix_filter_source_2_index", "mod_matrix_filter_source_2_list", None),
        ("mod_matrix_pitch_source_1_index", "mod_matrix_pitch_source_1_list", None),
        ("mod_matrix_pitch_source_2_index", "mod_matrix_pitch_source_2_list", None),
        ("mod_matrix_shape_source_index", "mod_matrix_shape_source_list", None),
        ("mod_matrix_lfo_source_index", "mod_matrix_lfo_source_list", None),
        ("mod_matrix_source_1_index", "mod_matrix_source_1_list", None),
        ("mod_matrix_source_2_index", "mod_matrix_source_2_list", None),
        ("mod_matrix_source_3_index", "mod_matrix_source_3_list", None),
        ("mod_matrix_target_1_index", "mod_matrix_target_1_list", None),
        ("mod_matrix_target_2_index", "mod_matrix_target_2_list", None),
        ("mod_matrix_target_3_index", "mod_matrix_target_3_list", None),
    ),
    "InstrumentMeld": (
        ("selected_engine", None, ("A", "B")),
        ("mono_poly", None, ("Mono", "Poly")),
        ("poly_voices", None, None),
        ("unison_voices", None, None),
    ),
    "OriginalSimpler": (
        ("retrigger", None, ("Off", "On")),
    ),
}

# Simpler's one-shot actions, run on its sample (crop, reverse) or itself.
ACTIONS = {
    "OriginalSimpler": ("crop", "reverse", "warp_double", "warp_half"),
}

# Wavetable's matrix columns as its window shows them. Spike C confirms the LOM's source order in Live.
WAVETABLE_SOURCES = ("Amp", "Env 2", "Env 3", "LFO 1", "LFO 2", "Velocity", "Note", "Pitch Bend", "Pressure",
                     "Mod Wheel", "Random")


def class_of(device):
    try:
        cls = str(getattr(device, "class_name", "") or "")
    except LIVE_ERRORS:
        return None
    return cls if cls in SUPPORTED else None


def _contains(devices, device):
    return any(same(device, other) for other in devices)


class Located:
    """A synth and where it sits: the Rack around it (when the focused device is that Rack), its track and the device
    at the top of the track's chain that holds it."""
    __slots__ = ("synth", "cls", "rack", "chain", "track", "top", "nested")

    def __init__(self, synth, cls, rack=None, chain=None, track=None, top=None, nested=False):
        self.synth, self.cls, self.rack, self.chain = synth, cls, rack, chain
        self.track, self.top, self.nested = track, top, nested


def wrapped(device):
    """(synth, chain) when `device` is a Rack with exactly one chain holding exactly one supported synth, none of whose
    parameters a Rack Macro drives. Factory Instrument Racks map their Macros, which disables the synth's own knobs:
    those keep their Macro banks."""
    try:
        if not getattr(device, "can_have_chains", False) or getattr(device, "can_have_drum_pads", False):
            return None
        chains = list(getattr(device, "chains", ()) or ())
        if len(chains) != 1:
            return None
        inner = list(getattr(chains[0], "devices", ()) or ())
        if len(inner) != 1 or class_of(inner[0]) is None:
            return None
        if any(not getattr(p, "is_enabled", True) for p in list(inner[0].parameters)[1:]):
            return None
        return inner[0], chains[0]
    except LIVE_ERRORS:
        return None


def locate(device, song=None, track=None):
    """The supported synth `device` is, or wraps, with its track and top-level device; None otherwise."""
    if device is None:
        return None
    try:
        cls = class_of(device)
        rack = chain = None
        if cls is not None:
            synth = device
        else:
            found = wrapped(device)
            if found is None:
                return None
            synth, chain = found
            rack = device
            cls = class_of(synth)
        if song is None and track is None:
            return Located(synth, cls, rack, chain)
        tracks = [track] if track is not None else (
            list(getattr(song, "tracks", ())) + list(getattr(song, "return_tracks", ())) + [getattr(song, "master_track", None)])
        top = owner = None
        node = synth
        depth = 0
        for _ in range(12):
            if node is None:
                break
            parent = getattr(node, "canonical_parent", None)
            owner = next((t for t in tracks if t is not None and same(parent, t)), None)
            if owner is not None:
                if _contains(getattr(owner, "devices", ()), node):
                    top = node
                break
            node = parent
            depth += 1
        nested = top is None or not (same(top, synth) or (rack is not None and same(top, rack)))
        return Located(synth, cls, rack, chain, owner, top, nested)
    except LIVE_ERRORS:
        return None


def position_of(loc):
    if loc is None or loc.track is None or loc.top is None:
        return -1
    try:
        for i, device in enumerate(getattr(loc.track, "devices", ()) or ()):
            if same(device, loc.top):
                return i
    except LIVE_ERRORS:
        pass
    return -1


def _labels(value):
    try:
        return [str(v)[:40] for v in list(value)[:MAX_ITEMS]]
    except (TypeError,) + LIVE_ERRORS:
        return None


def prop_value(device, name):
    try:
        value = getattr(device, name)
    except LIVE_ERRORS:
        return None
    if isinstance(value, bool):
        return int(value)
    if isinstance(value, int):
        return value
    if is_number(value):
        return round(float(value), 4)
    return None


def props_of(device, cls):
    """{name: value} of the properties this synth has, and {name: labels}."""
    values, options = {}, {}
    for name, list_name, labels in PROPS.get(cls, ()):
        value = prop_value(device, name)
        if value is None:
            continue
        values[name] = value
        choices = _labels(getattr(device, list_name, None)) if list_name else None
        if choices is None and labels:
            choices = list(labels)
        if choices:
            options[name] = choices
    return values, options


class Bank:
    """The knobs of one scope drive these parameter indices of one synth; `watch` are the indices whose values the
    host also wants (visibility rules, drawings)."""

    def __init__(self, scope, indices, title, synth, instance, watch=()):
        self.scope, self.title, self.synth, self.instance = scope, title, synth, instance
        self.indices = (list(indices) + [None] * MAX_BANK)[:MAX_BANK]
        self.watch = [i for i in watch if type(i) is int][:MAX_WATCH]
        self.known_layout = None
        self.cache = None

    def banks(self):
        count = len(self.synth.parameters)
        if self.cache is not None and self.cache[0] == count:
            return self.cache[1]
        params = list(self.synth.parameters)
        row = [params[i] if i is not None and 1 <= i < len(params) else None for i in self.indices]
        banks = [(self.title, row)]
        self.cache = (count, banks)
        return banks

    def watched(self):
        params = list(self.synth.parameters)
        return [params[i] for i in self.watch if 0 <= i < len(params)], [i for i in self.watch if 0 <= i < len(params)]


class SynthControl:
    def __init__(self):
        self.ids = []           # [(synth, id)]: a session-local id per synth, resolved with `same()`.
        self.next_id = 1
        self.banks = {}         # scope -> Bank
        self.read_state = None
        self.load_state = None
        self.inflight = None
        self.cache = None
        self.miss = None
        self.matrix_cache = None
        self.matrix_dirty = True

    # -- state -------------------------------------------------------------------------------------

    def reset(self):
        self.ids = []
        self.next_id = 1
        self.banks = {}
        self.read_state = self.load_state = self.inflight = self.cache = self.miss = self.matrix_cache = None
        self.matrix_dirty = True

    def invalidate(self):
        """A device or its parameter list changed: forget cached parameter objects."""
        self.cache = self.miss = None
        self.matrix_dirty = True
        for bank in self.banks.values():
            bank.cache = None

    def after_swap(self):
        self.banks = {}
        self.cache = self.miss = self.matrix_cache = None
        self.matrix_dirty = True

    def instance_id(self, synth):
        alive = []
        found = None
        for device, ident in self.ids:
            try:
                _ = device.parameters
            except LIVE_ERRORS:
                continue    # Deleted from the Set: its id is never handed out again.
            alive.append((device, ident))
            if found is None and same(device, synth):
                found = ident
        self.ids = alive[-64:]
        if found is None:
            found = self.next_id
            self.next_id += 1
            self.ids.append((synth, found))
        return found

    def by_id(self, ident):
        for device, known in self.ids:
            if known == ident:
                try:
                    _ = device.parameters
                    return device
                except LIVE_ERRORS:
                    return None
        return None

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
        """The `synth` state field, or None when no supported synth is in focus."""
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
        synth = loc.synth
        params = list(synth.parameters)
        key = (synth, len(params))
        try:
            fresh = self.cache is not None and self.cache[0] == key and not refresh
        except LIVE_ERRORS:
            fresh = False
        if not fresh:
            names = [str(getattr(p, "original_name", "") or getattr(p, "name", "") or "") for p in params]
            layout = hashlib.sha256(json.dumps([loc.cls] + names, ensure_ascii=True).encode("ascii")).hexdigest()[:24]
            self.cache = (key, names, layout)
        _, names, layout = self.cache
        ident = self.instance_id(synth)
        bank = self.banks.get(scope)
        known = bank is not None and same(bank.synth, synth) and bank.known_layout == layout
        disabled = []
        for i, p in enumerate(params[1:], start=1):
            try:
                if not getattr(p, "is_enabled", True):
                    disabled.append(i)
            except LIVE_ERRORS:
                continue
        values, _ = props_of(synth, loc.cls)
        sample = getattr(synth, "sample", None) if loc.cls == "OriginalSimpler" else None
        return dict(
            id=ident, cls=loc.cls, kind=SUPPORTED[loc.cls], name=name_of(synth), track=name_of(loc.track),
            rack=name_of(loc.rack), chain=name_of(loc.chain), position=position_of(loc), count=len(params),
            layout=layout, names=[] if known else names, scope=scope, nested=bool(loc.nested),
            locked=scope == "device" and pages.locked_device is not None, disabled=disabled[:MAX_ITEMS],
            props=values, sample=name_of(sample, 48) if sample is not None else None,
            actions=list(ACTIONS.get(loc.cls, ())))

    def _scoped(self, song, pages, reference):
        """The scope's bank when it still drives the synth in focus, else None."""
        scope, device = self.focus(song, pages, reference)
        bank = self.banks.get(scope) if scope else None
        if bank is None or device is None:
            return None
        loc = locate(device)
        if loc is None or not same(loc.synth, bank.synth):
            return None
        return bank

    def values(self, song, pages, reference=None):
        """The `synthValues` field: `[index, norm, text]` of each watched parameter, for the bound synth."""
        bank = self._scoped(song, pages, reference)
        if bank is None or not bank.watch:
            return None
        try:
            params, indices = bank.watched()
        except LIVE_ERRORS:
            return None
        return dict(id=self.instance_id(bank.synth),
                    values=[[i, round(norm_of(p), 5), text_of(p)] for i, p in zip(indices, params)])

    def options(self, song, pages, reference=None):
        """The `synthOptions` field: choices of the properties and of each watched quantized parameter (`p<index>`)."""
        bank = self._scoped(song, pages, reference)
        if bank is None:
            return None
        loc = locate(bank.synth)
        if loc is None:
            return None
        _, options = props_of(bank.synth, loc.cls)
        try:
            params, indices = bank.watched()
        except LIVE_ERRORS:
            params, indices = [], []
        for i, p in zip(indices, params):
            try:
                if getattr(p, "is_quantized", False):
                    items = _labels(getattr(p, "value_items", ()) or ())
                    if items:
                        options["p%d" % i] = items
            except LIVE_ERRORS:
                continue
        return dict(id=self.instance_id(bank.synth), options=options)

    def matrix(self, song, pages, reference=None, refresh=False):
        """The `synthMatrix` field: Wavetable's routed targets and their non-zero amounts (-1...1) per source.

        `visible_modulation_target_names` only reports rows being added or removed, not amounts changing, so the
        amounts are read again on the reconcile tick (`refresh`) and after every matrix command."""
        bank = self._scoped(song, pages, reference)
        if bank is None or class_of(bank.synth) != "InstrumentVector":
            self.matrix_cache = None
            return None
        if not (refresh or self.matrix_dirty) and self.matrix_cache is not None and same(self.matrix_cache[0], bank.synth):
            return self.matrix_cache[1]
        synth = bank.synth
        rows = []
        try:
            targets = list(getattr(synth, "visible_modulation_target_names", ()) or ())
            get = getattr(synth, "get_modulation_value")
            for t, target in enumerate(targets[:32]):
                amounts = []
                for s in range(len(WAVETABLE_SOURCES)):
                    try:
                        value = float(get(t, s))
                    except LIVE_ERRORS:
                        break
                    if abs(value) > 1e-4:
                        amounts.append([s, round(value, 4)])
                rows.append([str(target)[:40], amounts])
        except LIVE_ERRORS:
            rows = []
        result = dict(id=self.instance_id(synth), sources=list(WAVETABLE_SOURCES), rows=rows)
        self.matrix_cache = (synth, result)
        self.matrix_dirty = False
        return result

    # -- banks ----------------------------------------------------------------------------------

    def banks_for(self, device, scope):
        """`[(title, params)]` while a bank is bound to this scope's synth, else None (normal banks)."""
        bank = self.banks.get(scope)
        if bank is None or device is None:
            return None
        loc = locate(device)
        if loc is None or not same(loc.synth, bank.synth):
            self.banks.pop(scope, None)    # The device changed under the bank: its indices mean nothing now.
            return None
        try:
            return bank.banks()
        except LIVE_ERRORS:
            self.banks.pop(scope, None)
            return None

    # -- commands -------------------------------------------------------------------------------

    def apply(self, cmd, song, pages, reference=None):
        """(ok, message) for a `synth.*` command."""
        action = cmd.get("action")
        handler = {
            "synth.bind": self._bind, "synth.read": self._read, "synth.set": self._set, "synth.prop": self._prop,
            "synth.action": self._action, "synth.matrix": self._matrix, "synth.insert": self._insert,
            "synth.rename": self._rename, "synth.dump": self._dump,
        }.get(action)
        if handler is None:
            return False, ""
        return handler(cmd, song, pages, reference)

    def _target(self, cmd, song, pages, reference):
        """The synth a command is for: the one with `deviceId`, else the one in focus."""
        wanted = cmd.get("deviceId")
        if type(wanted) is int:
            return self.by_id(wanted)
        loc = locate(self.focus(song, pages, reference)[1] or pages.device(song))
        return loc.synth if loc is not None else None

    def _bind(self, cmd, song, pages, reference):
        scope, indices, watch = cmd.get("scope"), cmd.get("indices"), cmd.get("watch", [])
        if scope not in SCOPES or not isinstance(indices, list) or len(indices) > MAX_BANK:
            return False, "Bad synth bank"
        if not all(i is None or type(i) is int for i in indices) or not isinstance(watch, list):
            return False, "Bad synth bank"
        self.banks.pop(scope, None)
        pages.bank_cache = pages.sound.bank_cache = None
        if not indices:
            return True, ""
        _, device = self.focus(song, pages, reference, scope)
        loc = locate(device, song)
        if loc is None:
            return False, "No synth here"
        title = cmd.get("title")
        title = str(title)[:14] if isinstance(title, str) and title else SUPPORTED[loc.cls]
        bank = Bank(scope, indices, title, loc.synth, self.instance_id(loc.synth), watch)
        bank.known_layout = cmd.get("knownLayout")
        self.banks[scope] = bank
        self.matrix_dirty = True
        if scope == "device":
            pages.device_bank = 0
        else:
            pages.sound.bank = 0
        return True, ""

    def _read(self, cmd, song, pages, reference):
        token, start, count = cmd.get("token"), cmd.get("start"), cmd.get("count")
        if any(type(v) is not int for v in (token, start, count)) or start < 0 or count < 0:
            return False, "Bad synth read"
        synth = self._target(cmd, song, pages, reference)
        if synth is None:
            return False, "That synth isn't here any more"
        try:
            params = list(synth.parameters)[start:start + min(count, MAX_CHUNK)]
            norms = [round(norm_of(p), 6) for p in params]
            raws = [raw_of(p) for p in params]
            steps = [1 if getattr(p, "is_quantized", False) else 0 for p in params]
        except LIVE_ERRORS:
            return False, "That synth isn't here any more"
        self.read_state = dict(token=token, start=start, id=self.instance_id(synth), values=norms, raw=raws,
                               quantized=steps, total=len(synth.parameters))
        return True, ""

    def _set(self, cmd, song, pages, reference):
        values = cmd.get("values")
        if not isinstance(values, list) or len(values) > MAX_SET:
            return False, "Bad synth write"
        synth = self._target(cmd, song, pages, reference)
        if synth is None:
            return False, "That synth isn't here any more"
        raw = cmd.get("raw") is True
        undo = cmd.get("undo", len(values) > 1) is True
        try:
            params = list(synth.parameters)
        except LIVE_ERRORS:
            return False, "That synth isn't here any more"
        # A recall, VARIATION or patch load is one Undo step; a snapshot blend sweep isn't grouped (`undo: false`).
        applied = grouped(song, lambda: write(params, values, raw=raw), enabled=undo and len(values) > 1)
        return applied > 0 or not values, ""

    def _prop(self, cmd, song, pages, reference):
        name, value = cmd.get("name"), cmd.get("value")
        synth = self._target(cmd, song, pages, reference)
        cls = class_of(synth)
        spec = next((p for p in PROPS.get(cls, ()) if p[0] == name), None)
        if synth is None or spec is None or not is_number(value):
            return False, "Can't set that here"
        current = getattr(synth, name, None)
        _, options = props_of(synth, cls)
        if isinstance(current, bool):
            value = bool(value)
        elif isinstance(current, int):
            value = int(value)
            choices = options.get(name)
            if value < 0 or (choices and value >= len(choices)):
                return False, "No such choice"
        try:
            setattr(synth, name, value)
        except LIVE_ERRORS:
            return False, "Live won't change that from a script"
        self.matrix_dirty = True
        return True, ""

    def _action(self, cmd, song, pages, reference):
        name = cmd.get("name")
        synth = self._target(cmd, song, pages, reference)
        cls = class_of(synth)
        if synth is None or name not in ACTIONS.get(cls, ()):
            return False, "Can't do that here"
        sample = getattr(synth, "sample", None)
        method = getattr(sample, name, None) or getattr(synth, name, None)
        if not callable(method):
            if sample is None:
                return False, "Simpler has no sample"
            return False, "This Live version can't %s from a script" % name.replace("_", " ")
        try:
            method()
        except LIVE_ERRORS:
            return False, "Live refused " + name.replace("_", " ")
        return True, ""

    def _matrix(self, cmd, song, pages, reference):
        """Wavetable: `add` a parameter (by index) as a matrix target and set one source's amount, or `set` an amount on
        a target already in the matrix (by its row)."""
        op, source, amount = cmd.get("op"), cmd.get("source"), cmd.get("amount")
        synth = self._target(cmd, song, pages, reference)
        if synth is None or class_of(synth) != "InstrumentVector":
            return False, "No Wavetable here"
        if type(source) is not int or not 0 <= source < len(WAVETABLE_SOURCES) or not is_number(amount):
            return False, "Bad matrix edit"
        amount = max(-1.0, min(1.0, float(amount)))
        try:
            targets = list(synth.visible_modulation_target_names)
            if op == "add":
                index = cmd.get("param")
                params = list(synth.parameters)
                if type(index) is not int or not 1 <= index < len(params):
                    return False, "Bad matrix edit"
                param = params[index]
                check = getattr(synth, "is_parameter_modulatable", None)
                if callable(check) and not check(param):
                    return False, "%s can't be modulated" % name_of(param, 24)
                wanted = str(getattr(param, "name", ""))
                if wanted not in targets:
                    synth.add_parameter_to_modulation_matrix(param)
                    targets = list(synth.visible_modulation_target_names)
                if wanted not in targets:
                    return False, "Live didn't add %s to the matrix" % wanted[:24]
                row = targets.index(wanted)
            elif op == "set":
                row = cmd.get("row")
                if type(row) is not int or not 0 <= row < len(targets):
                    return False, "Bad matrix edit"
            else:
                return False, "Bad matrix edit"
            synth.set_modulation_value(row, source, amount)
        except LIVE_ERRORS:
            return False, "Live refused the matrix edit"
        self.matrix_dirty = True
        return True, ""

    def _rename(self, cmd, song, pages, reference):
        name = cmd.get("name")
        synth = self._target(cmd, song, pages, reference)
        if synth is None or not isinstance(name, str) or not name.strip():
            return False, "Bad name"
        try:
            synth.name = name.strip()[:64]
        except LIVE_ERRORS:
            return False, "Live won't rename this device"
        return True, ""

    # -- a fresh device -------------------------------------------------------------------------

    def busy(self, pages):
        if self.inflight is None:
            return False
        if pages.places.pending_load is None and time.monotonic() - self.inflight["started"] > IN_FLIGHT_SECONDS:
            self.inflight = None
            return False
        return True

    @staticmethod
    def browser_item(browser, kind):
        """Live's browser item for the device itself (Instruments › Wavetable), not one of its presets."""
        root = getattr(browser, "instruments", None)
        wanted = kind.lower()
        try:
            children = getattr(root, "children", None)
            if children is None:
                children = getattr(root, "iter_children", ())
            for child in children or ():
                if str(child.name).lower() == wanted and getattr(child, "is_loadable", False):
                    return child
        except LIVE_ERRORS:
            return None
        return None

    def _insert(self, cmd, song, pages, reference):
        """Load a fresh synth of class `cls` onto the selected track through the deferred browser pipeline (Hot-Swap
        exit, focus, settle, misdirect check). It takes the place of the track's instrument when it has one. Progress
        is reported in `synthLoad` under `token`, with the new device's id once it's there."""
        cls, token = cmd.get("cls"), cmd.get("token")
        if cls not in SUPPORTED or type(token) is not int:
            return False, "Bad synth"
        places = pages.places
        if self.busy(pages) or places.pending_load is not None:
            return False, "Another load is still running"
        track = getattr(song.view, "selected_track", None)
        if not getattr(track, "has_midi_input", False) or getattr(track, "is_frozen", False):
            return False, "Select an unfrozen MIDI track"
        provider = getattr(places, "provider", None)
        item = self.browser_item(provider(), SUPPORTED[cls]) if callable(provider) else None
        if item is None:
            return False, "Live's browser has no %s" % SUPPORTED[cls]
        old = None
        for device in list(getattr(track, "devices", ()) or ()):
            if int(getattr(device, "type", 0) or 0) == 1:    # Live.Device.DeviceType.instrument
                old = device
                break
        self.inflight = dict(token=token, started=time.monotonic())
        self.load_state = dict(token=token, status="pending", message="", id=None)
        spec = dict(device=old, verb="New", on_done=self._done(token))
        places.stop()
        try:
            ok = places.begin_replacement(song, item, track, spec)
        except Exception:
            places.complete(spec, False, "Couldn't load " + SUPPORTED[cls])
            return False, "Couldn't load " + SUPPORTED[cls]
        if not ok:
            places.complete(spec, False, places.status or "Couldn't load " + SUPPORTED[cls])
            return False, places.status or "Couldn't load " + SUPPORTED[cls]
        return True, places.status or "Loading %s…" % SUPPORTED[cls]

    def _done(self, token):
        def done(ok, message, new=None):
            if self.inflight is not None and self.inflight.get("token") == token:
                self.inflight = None
            ident = self.instance_id(new) if ok and new is not None and class_of(new) else None
            self.load_state = dict(token=token, status="done" if ok else "failed", message=str(message or "")[:96],
                                   id=ident)
        return done

    # -- debug dump (Phase 0, Spike A) ------------------------------------------------------------

    def _dump(self, cmd, song, pages, reference):
        """Write everything Live says about the synth in focus to Application Support, for layouts and tests."""
        synth = self._target(cmd, song, pages, reference)
        cls = class_of(synth)
        if synth is None:
            return False, "Focus a native synth first"
        rows = []
        for i, p in enumerate(list(synth.parameters)):
            row = dict(index=i, name=name_of(p, 96), original=str(getattr(p, "original_name", "") or ""),
                       min=getattr(p, "min", None), max=getattr(p, "max", None), value=raw_of(p),
                       quantized=bool(getattr(p, "is_quantized", False)), enabled=bool(getattr(p, "is_enabled", True)))
            try:
                row["items"] = _labels(getattr(p, "value_items", ()) or ()) or []
                lo, hi = float(p.min), float(p.max)
                row["texts"] = [str(p.str_for_value(lo + (hi - lo) * f)) for f in (0, 0.25, 0.5, 0.75, 1)]
            except LIVE_ERRORS:
                pass
            rows.append(row)
        props = {}
        for attr in dir(synth):
            if attr.startswith("_") or attr.startswith("add_") or attr.startswith("remove_"):
                continue
            try:
                value = getattr(synth, attr)
            except Exception:
                continue
            if isinstance(value, (bool, int, float, str)):
                props[attr] = value
            elif not callable(value):
                labels = _labels(value)
                props[attr] = labels if labels is not None else type(value).__name__
            else:
                props[attr] = "method"
        folder = os.path.expanduser("~/Library/Application Support/MK3Live/NativeDumps")
        try:
            os.makedirs(folder, exist_ok=True)
            with open(os.path.join(folder, "%s.json" % cls), "w") as handle:
                json.dump(dict(cls=cls, parameters=rows, properties=props), handle, indent=1, default=str)
        except OSError as err:
            return False, "Couldn't write the dump: %s" % err
        return True, "Dumped %s · %d parameters" % (SUPPORTED[cls], len(rows))
