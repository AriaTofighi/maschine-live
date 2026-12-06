"""Live-thread controller pages. Bind every relative edit to its published target."""
import time
from .step import Steps
from .browser import Places
from .session_pages import Keys, Launcher


def name(obj):
    return str(obj.name)[:48]


def nudge(param, steps, fine=False):
    if param is None or not param.is_enabled or type(steps) is not int or abs(steps) > 1024:
        return False
    unit = 1 if param.is_quantized else (param.max - param.min) / (1270 if fine else 127)
    param.value = max(param.min, min(param.max, param.value + steps * unit))
    return True


class Pages:
    modes = ("Drum", "Mixer", "Device", "Session", "Keys", "Step", "Browser")
    layers = ("Volume", "Pan", "Send", "Mute", "Solo", "Arm")

    def __init__(self, highlight=None, browser=None, library_config=None):
        self.places = Places(browser, library_config)
        self.steps = Steps()
        self.launcher = Launcher()
        self.keys = Keys()
        self.highlight = highlight
        self.ring = None
        self.mode = "Drum"
        self.offset = 0
        self.returns = False
        self.layer = 0
        self.send = 0
        self.device_bank = 0
        self.binding = None
        self.generation = 0
        self.gestures = {}
        self.formatted = []

    def set_ring(self, rect):
        if self.ring != rect:
            if self.highlight:
                self.highlight(*(rect or (-1, -1, -1, -1, False)))
            self.ring = rect

    def end(self, index):
        touch = self.gestures.pop(index, None)
        if touch and touch[1] is not None:
            try:
                touch[1].end_gesture()
            except (AttributeError, RuntimeError, TypeError, ValueError):
                pass   # Live can delete the device while the encoder is touched.

    def expire(self):
        now = time.monotonic()
        for index, (_, _, deadline) in list(self.gestures.items()):
            if now >= deadline:
                self.end(index)

    def close(self):
        self.formatted.clear()
        self.launcher.close()
        self.places.close()
        for index in list(self.gestures):
            self.end(index)
        self.set_ring(None)
        self.binding = None

    def bind(self, key):
        try:
            same = key == self.binding
        except (RuntimeError, TypeError):
            same = False
        if not same:
            for index in list(self.gestures):
                self.end(index)
            self.generation += 1
            self.binding = key

    def tracks(self, song):
        return list(song.return_tracks) + [song.master_track] if self.returns else list(song.visible_tracks)

    def strips(self, song):
        tracks = self.tracks(song)
        self.offset = min(self.offset, max(0, len(tracks) - 1) // 8 * 8)
        return tracks[self.offset:self.offset + 8]

    def device(self, song):
        track = song.view.selected_track
        return track.view.selected_device or next(iter(track.devices), None)

    def device_parameters(self, device):
        if device is None:
            return []
        params = list(device.parameters)[1:]  # Device On has its own control in Live.
        if device.can_have_chains and getattr(device, "visible_macro_count", 0):
            params = params[:device.visible_macro_count]
        self.device_bank = min(self.device_bank, max(0, len(params) - 1) // 8)
        return params[self.device_bank * 8:self.device_bank * 8 + 8]

    def mixer_param(self, strip):
        mixer = strip.mixer_device
        if self.layer == 0:
            return mixer.volume
        if self.layer == 1:
            return mixer.panning
        if self.layer == 2 and self.send < len(mixer.sends):
            return mixer.sends[self.send]
        return None

    def channel_state(self, song):
        if self.mode == "Mixer":
            strips = self.strips(song)
            params = [self.mixer_param(strip) for strip in strips]
            key = (self.mode, self.returns, self.offset, self.layer, self.send, tuple(strips), tuple(params))
            self.bind(key)
            self.set_ring((self.offset, 0, len(strips), 1, False) if strips and not self.returns and song.scenes else None)
            return strips, params
        device = self.device(song)
        params = self.device_parameters(device)
        self.bind((self.mode, song.view.selected_track, device, self.device_bank, tuple(params)))
        self.set_ring(None)
        return [], params

    def format_value(self, param):
        value = param.value
        for i in reversed(range(len(self.formatted))):
            other, previous, text = self.formatted[i]
            try:
                same = other == param
            except (RuntimeError, TypeError):
                # Live can delete the device while its formatted value is cached.
                self.formatted.pop(i)
                continue
            if same:
                if previous == value:
                    return text
                self.formatted.pop(i)
                break
        text = str(param.str_for_value(value))
        if len(self.formatted) >= 16:
            self.formatted.pop(0)
        self.formatted.append((param, value, text))
        return text

    @staticmethod
    def meter(track):
        return max(0, min(8, round(float(getattr(track, "output_meter_level", 0)) * 8))) if track.has_audio_output else 0

    def snapshot(self, song):
        mode = self.mode
        if mode == "Browser":
            return self.places.snapshot(self, song)
        if mode == "Step":
            return self.steps.snapshot(self, song)
        if mode == "Session":
            return self.launcher.snapshot(self, song)
        if mode == "Keys":
            return self.keys.snapshot(self, song)
        if mode == "Drum":
            return dict(mode=mode, generation=self.generation)
        strips, params = self.channel_state(song)
        rows = []
        if mode == "Mixer":
            layer = self.layers[self.layer]
            title = ("Returns/Main" if self.returns else "Mixer") + " · " + layer
            if layer == "Send" and self.send < len(song.return_tracks):
                title += " " + name(song.return_tracks[self.send])
            for track, param in zip(strips, params):
                if param is not None:
                    value = self.format_value(param) if param.is_enabled else "Disabled"
                elif layer in ("Mute", "Solo", "Arm") and self.switch_available(song, track):
                    value = "On" if getattr(track, layer.lower()) else "Off"
                else:
                    value = "—"
                meter = self.meter(track)
                rows.append(dict(label=name(track), value=str(value)[:32], selected=track == song.view.selected_track, meter=meter))
            footer = "Arrows: bank · 4D: layer · Push: returns · Up/down: send"
        else:
            device = self.device(song)
            title = "Device · " + (name(device) if device else "None")
            rows = [dict(label=name(p), value=self.format_value(p)[:32] if p.is_enabled else "Disabled") for p in params]
            footer = "Arrows: parameters · 4D: device · Shift: fine"
        return dict(mode=mode, generation=self.generation, title=title, rows=rows, footer=footer)

    def switch_available(self, song, track):
        return self.layer in (3, 4) and track != song.master_track or self.layer == 5 and track.can_be_armed

    def apply(self, cmd, song):
        action = cmd["action"]
        if action == "page.mode":
            mode = cmd.get("mode")
            if mode not in self.modes:
                return False
            if mode != self.mode:
                self.close()
                self.mode = mode
                self.generation += 1
            return True
        if self.mode == "Browser":
            return self.places.apply(self, song, cmd)
        if self.mode == "Step":
            return self.steps.apply(self, song, cmd)
        if self.mode == "Session":
            return self.launcher.apply(self, song, cmd)
        if self.mode == "Keys":
            return self.keys.apply(self, song, cmd)
        if self.mode not in ("Mixer", "Device"):
            return False
        strips, params = self.channel_state(song)
        if cmd.get("generation") != self.generation:
            return False
        step = cmd.get("delta", 0)
        if type(step) is not int:
            return False
        if action == "page.bank":
            if self.mode == "Mixer":
                self.offset = max(0, self.offset + 8 * step)
            else:
                self.device_bank = max(0, self.device_bank + step)
            return True
        if action == "page.axis":
            if self.mode == "Mixer":
                if cmd.get("axis") == "vertical":
                    self.send = max(0, min(len(song.return_tracks) - 1, self.send + step))
                else:
                    self.layer = (self.layer + step) % len(self.layers)
            else:
                track = song.view.selected_track
                devices = list(track.devices)
                if devices:
                    current = self.device(song)
                    index = devices.index(current) if current in devices else 0
                    song.view.select_device(devices[max(0, min(len(devices) - 1, index + step))])
                    self.device_bank = 0
            return True
        if action == "page.push" and self.mode == "Mixer":
            self.returns = not self.returns
            self.offset = 0
            return True
        index = cmd.get("index")
        if type(index) is not int or not 0 <= index < len(params):
            return False
        if self.mode == "Mixer" and action == "page.soft":
            if self.layer < 3:
                song.view.selected_track = strips[index]
            elif self.switch_available(song, strips[index]):
                field = self.layers[self.layer].lower()
                setattr(strips[index], field, not getattr(strips[index], field))
            else:
                return False
            return True
        param = params[index]
        token = cmd.get("gesture")
        touch = self.gestures.get(index)
        if action == "page.touch" and token:
            self.end(index)
            self.gestures[index] = (token, None, time.monotonic() + 0.75)
            return True
        if token and (not touch or touch[0] != token):
            return False
        if action == "page.release" and token:
            self.end(index)
            return True
        if action == "page.held" and token:
            self.gestures[index] = (token, touch[1], time.monotonic() + 0.75)
            return True
        if action == "page.nudge" and param is not None and param.is_enabled:
            if touch and token and touch[1] is None:
                param.begin_gesture()
                self.gestures[index] = (token, param, time.monotonic() + 0.75)
            return nudge(param, step, cmd.get("fine") is True)
        return False
