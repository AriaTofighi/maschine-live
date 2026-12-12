"""Knobs follow the sound under your fingers on the Drum, Keys and Chords pages.

Keys and Chords edit the instrument on the track the pads play. Drum edits the focused pad's first
device (Simpler, Drum Sampler, …) or, in Kit mode, the Drum Rack itself. Each knob edit is a Live
gesture, like on the Device page.
"""

from .banks import device_banks
from .parameters import ParameterGestures, name, parameter_row
from .drums import performance_route, visible_rack

INSTRUMENT = 1  # Live.Device.DeviceType.instrument


PAD_PAGES = ("Drum", "Keys", "Chords")


def editor_focus(song, pages, reference=None, scope=None):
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


def instrument(track):
    devices = list(getattr(track, "devices", ()) or ())
    return next((d for d in devices if int(getattr(d, "type", 0) or 0) == INSTRUMENT), devices[0] if devices else None)


class Sound(ParameterGestures):
    def __init__(self):
        super().__init__()
        self.snapshot_route = None
        self.bank = 0
        self.kit = False
        self.generation = 0
        self.binding = None
        self.params = []
        self.device = None
        self.bank_cache = None
        self.pigments = None  # PigmentsControl: a bank of host-chosen Pigments indices replaces the normal banks
        self.synth = None     # SynthControl: the same for Live's native synths

    def target(self, song, pad_mode, reference=None):
        """(track, device, scope label) for the page's pads."""
        try:
            track, _ = self.snapshot_route or performance_route(song)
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
                return track, devices[0], name(pad)[:20] or "Pad"
            return track, rack, "Kit"
        return track, instrument(track), "Instrument"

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
        rows = [parameter_row(param, format_value) for param in self.params]
        names = [b[0] for b in banks]
        return dict(mode="Device", generation=self.generation,
                    title=name(device) if device is not None else "No instrument",
                    subtitle=(names[self.bank] if names else "") + (" · " + scope if scope else ""),
                    rows=rows, banks=names, activeBank=self.bank, scope=scope, track=name(track),
                    footer="" if device is not None else "Add an instrument to " + name(track))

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
        return self.adjust(cmd, index, self.params[index], cmd.get("delta"))
