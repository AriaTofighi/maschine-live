"""Knobs follow the sound under your fingers on the Drum, Keys and Chords pages.

Keys and Chords edit the instrument on the track the pads play. Drum edits the focused pad's first
device (Simpler, Drum Sampler, …) or, in Kit mode, the Drum Rack itself. Each knob edit is a Live
gesture, like on the Device page.
"""
import time

from .banks import device_banks, param_norm, param_bipolar
from .drums import performance_route, visible_rack

INSTRUMENT = 1  # Live.Device.DeviceType.instrument


def _name(obj):
    return str(getattr(obj, "name", "") or "")[:48]


def instrument(track):
    devices = list(getattr(track, "devices", ()) or ())
    return next((d for d in devices if int(getattr(d, "type", 0) or 0) == INSTRUMENT), devices[0] if devices else None)


class Sound:
    def __init__(self):
        self.bank = 0
        self.kit = False
        self.generation = 0
        self.binding = None
        self.gestures = {}
        self.params = []
        self.device = None
        self.bank_cache = None
        self.pigments = None  # PigmentsControl: a bank of host-chosen Pigments indices replaces the normal banks
        self.synth = None     # SynthControl: the same for Live's native synths
        self.last_param = None  # (param, monotonic time) of the last knob touched or turned

    def target(self, song, pad_mode, reference=None):
        """(track, device, scope label) for the page's pads."""
        try:
            track, _ = performance_route(song)
        except (AttributeError, RuntimeError, TypeError, ValueError):
            track = None
        track = track or reference or song.view.selected_track
        if pad_mode == "Drum":
            rack = visible_rack(getattr(track, "devices", ()) or ())
            if rack is None:
                return track, instrument(track), "Track"
            if self.kit:
                return track, rack, "Kit"
            pad = rack.view.selected_drum_pad
            chains = list(getattr(pad, "chains", ()) or ()) if pad is not None else []
            devices = list(getattr(chains[0], "devices", ()) or ()) if chains else []
            if devices:
                return track, devices[0], _name(pad)[:20] or "Pad"
            return track, rack, "Kit"
        return track, instrument(track), "Instrument"

    def end(self, index):
        touch = self.gestures.pop(index, None)
        if touch and touch[1] is not None:
            try:
                touch[1].end_gesture()
            except (AttributeError, RuntimeError, TypeError, ValueError):
                pass

    def close(self):
        for index in list(self.gestures):
            self.end(index)

    def reset(self):
        self.close()
        self.bank_cache = None
        self.binding = None
        self.device = None
        self.params = []
        self.last_param = None

    def _banks(self, device):
        if device is None:
            return []
        bound = self.pigments.banks_for(device, "sound") if self.pigments is not None else None
        if bound is None and self.synth is not None:
            bound = self.synth.banks_for(device, "sound")
        if bound is not None:
            # The host's Macros bank leads; Live's own banks follow so SHIFT + ◀ ▶ still reaches the rest.
            return list(bound) + list(self._plain_banks(device))
        return self._plain_banks(device)

    def _plain_banks(self, device):
        try:
            key = (device, len(getattr(device, "parameters", ()) or ()), int(getattr(device, "visible_macro_count", 0) or 0))
            if self.bank_cache is not None and self.bank_cache[0] == key:
                return self.bank_cache[1]
        except (AttributeError, RuntimeError, TypeError, ValueError):
            self.bank_cache = None
            return device_banks(device)
        banks = device_banks(device)
        self.bank_cache = (key, banks)
        return banks

    def expire(self):
        now = time.monotonic()
        for index, (_, _, deadline) in list(self.gestures.items()):
            if now >= deadline:
                self.end(index)

    def bind(self, song, pad_mode, reference=None):
        track, device, scope = self.target(song, pad_mode, reference)
        banks = self._banks(device)
        self.bank = max(0, min(self.bank, len(banks) - 1)) if banks else 0
        params = list(banks[self.bank][1]) if banks else []
        key = (pad_mode, track, device, self.bank, self.kit, tuple(params))
        try:
            same = key == self.binding
        except (RuntimeError, TypeError):
            same = False
        if not same:
            self.close()
            self.binding = key
            self.generation += 1
        self.device, self.params = device, params
        return track, device, scope, banks

    def snapshot(self, song, pad_mode, format_value, reference=None):
        track, device, scope, banks = self.bind(song, pad_mode, reference)
        rows = []
        for param in self.params:
            if param is None:
                rows.append(dict(label="", value="", norm=0.0, bipolar=False, quantized=False, disabled=True))
                continue
            enabled = bool(getattr(param, "is_enabled", True))
            rows.append(dict(automation=int(getattr(param, "automation_state", 0) or 0),
                             label=_name(param), value=format_value(param)[:32] if enabled else "Disabled",
                             norm=round(param_norm(param), 4), bipolar=param_bipolar(param),
                             quantized=bool(getattr(param, "is_quantized", False)), disabled=not enabled))
        names = [b[0] for b in banks]
        return dict(mode="Device", generation=self.generation,
                    title=_name(device) if device is not None else "No instrument",
                    subtitle=(names[self.bank] if names else "") + (" · " + scope if scope else ""),
                    rows=rows, banks=names, activeBank=self.bank, scope=scope, track=_name(track),
                    footer="" if device is not None else "Add an instrument to " + _name(track))

    def apply(self, cmd, song, pad_mode, reference=None):
        action = cmd["action"]
        if action == "sound.kit":
            self.kit = not self.kit
            self.bank = 0
            return True
        self.bind(song, pad_mode, reference)
        if cmd.get("generation") != self.generation:
            return False
        if action == "sound.bank":
            step = cmd.get("delta")
            if type(step) is not int:
                return False
            self.bank = max(0, self.bank + step)
            return True
        index = cmd.get("index")
        if type(index) is not int or not 0 <= index < len(self.params):
            return False
        param = self.params[index]
        token = cmd.get("gesture")
        touch = self.gestures.get(index)
        if action == "sound.touch" and token:
            self.end(index)
            self.gestures[index] = (token, None, time.monotonic() + 0.75)
            if param is not None:
                self.last_param = (param, time.monotonic())
            return True
        if token and (not touch or touch[0] != token):
            return False
        if action == "sound.release" and token:
            self.end(index)
            return True
        if action == "sound.held" and token:
            self.gestures[index] = (token, touch[1], time.monotonic() + 0.75)
            return True
        if action == "sound.nudge" and param is not None and getattr(param, "is_enabled", True):
            from .pages import nudge
            if touch and token and touch[1] is None:
                param.begin_gesture()
                self.gestures[index] = (token, param, time.monotonic() + 0.75)
            self.last_param = (param, time.monotonic())
            return nudge(param, cmd.get("delta"), cmd.get("fine") is True)
        return False
