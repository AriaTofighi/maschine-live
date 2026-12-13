"""Common Live-side protocol for the sound editors. Subclasses resolve device identity and layout."""
import hashlib
import json
import time

from .interop import LIVE_ERRORS, same, undo_step
from .param_io import norm_of, write
from .sound import editor_focus

SCOPES = ("device", "sound")
MAX_BANK = 8
MAX_CHUNK = 128
IN_FLIGHT_SECONDS = 20.0


def layout_hash(names):
    return hashlib.sha256(json.dumps(names, ensure_ascii=True).encode("ascii")).hexdigest()[:24]


class ParameterBank:
    def __init__(self, scope, indices, title):
        self.scope, self.title = scope, title
        self.indices = (list(indices) + [None] * MAX_BANK)[:MAX_BANK]
        self.known_layout = self.cache = None

    def banks(self):
        count = len(self.device.parameters)
        if self.cache is None or self.cache[0] != count:
            params = list(self.device.parameters)
            row = [params[i] if i is not None and 1 <= i < len(params) else None for i in self.indices]
            self.cache = count, [(self.title, row)]
        return self.cache[1]


class EditorControl:
    def __init__(self):
        self.inflight = self.read_state = self.cache = self.miss = None

    def _focus(self, song, pages, reference, refresh):
        scope, device = editor_focus(song, pages, reference)
        if device is None or (not refresh and same(self.miss, device)):
            return scope, None
        loc = self.locate(device, song)
        self.miss = device if loc is None else None
        return scope, loc

    def _fresh(self, key, refresh):
        return not refresh and self.cache is not None and same(self.cache[0], key)

    def banks_for(self, device, scope):
        bank = self._bank_for(scope)
        if bank is None or device is None:
            return None
        try:
            loc = self.locate(device)
            if loc is not None and same(loc.device, bank.device):
                return bank.banks()
        except LIVE_ERRORS:
            pass
        self._drop_bank(scope)
        return None

    def _read(self, cmd, song, pages, reference):
        token, start, count = cmd.get("token"), cmd.get("start"), cmd.get("count")
        if any(type(v) is not int for v in (token, start, count)) or start < 0 or count < 0:
            return False, "Bad %s read" % self.label
        device = self._target(cmd, song, pages, reference)
        if device is None:
            return False, self.missing
        try:
            params = list(device.parameters)[start:start + min(count, MAX_CHUNK)]
            state = dict(token=token, start=start, values=[round(norm_of(p), 6) for p in params])
            self._read_metadata(state, device, params)
        except LIVE_ERRORS:
            return False, self.missing
        self.read_state = state
        return True, ""

    def _read_metadata(self, state, device, params):
        pass

    def _set(self, cmd, song, pages, reference):
        values = cmd.get("values")
        if not isinstance(values, list) or len(values) > self.max_set:
            return False, "Bad %s write" % self.label
        device = self._target(cmd, song, pages, reference)
        if device is None:
            return False, self.missing
        try:
            params = list(device.parameters)
        except LIVE_ERRORS:
            return False, self.missing
        with undo_step(song, enabled=len(values) > 1 and cmd.get("undo", True) is True):
            applied = write(params, values, raw=self.supports_raw and cmd.get("raw") is True)
        return applied > 0 or not values, ""

    def _rename(self, cmd, song, pages, reference):
        name = cmd.get("name")
        if not isinstance(name, str) or not name.strip():
            return False, "Bad name"
        target = self._rename_target(cmd, song, pages, reference)
        if target is None:
            return False, self.missing
        try:
            target.name = name.strip()[:64]
        except LIVE_ERRORS:
            return False, "Live won't rename this device"
        return True, ""

    def busy(self, pages):
        if self.inflight and pages.places.pending_load is None and time.monotonic() - self.inflight["started"] > IN_FLIGHT_SECONDS:
            self.inflight = None
        return self.inflight is not None

    def _replace(self, token, places, song, item, track, spec, failure, pending):
        # Identity also protects a later session that happens to reuse the same token.
        request = dict(token=token, started=time.monotonic())
        self.inflight = request

        def done(ok, message, new=None):
            if self.inflight is request:
                self.inflight = None
                self._status(token, "done" if ok else "failed", str(message or "")[:96], new if ok else None)

        self._status(token, "pending", "", None)
        spec["on_done"] = done
        try:
            places.stop()
            ok = places.begin_replacement(song, item, track, spec)
        except Exception:
            places.complete(spec, False, failure)
            return False, failure
        if not ok:
            places.complete(spec, False, places.status or failure)
            return False, places.status or failure
        return True, places.status or pending
