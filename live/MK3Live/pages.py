"""Live-thread controller pages. Bind every relative edit to its published target."""
import time
from .drums import group_slot
from .banks import EFFECT_CONTROLS, device_banks, is_unconfigured_pigments, param_bipolar, param_norm
from .arrange_page import ArrangePage
from .step import Steps
from .studio import Studio
from .song_pads import SongPads
from .browser import Places
from .pigments import PigmentsControl, same
from .native_synths import SynthControl
from .session_pages import Chords, KeyState, Keys, Launcher
from .sound import Sound


def name(obj):
    return str(getattr(obj, "name", "") or "")[:48]


def nudge(param, steps, fine=False):
    if param is None or not getattr(param, "is_enabled", True) or type(steps) is not int or abs(steps) > 1024:
        return False
    unit = 1 if getattr(param, "is_quantized", False) else (param.max - param.min) / (1270 if fine else 127)
    param.value = max(param.min, min(param.max, param.value + steps * unit))
    return True


def _row_from_param(param, format_fn):
    if param is None:
        return dict(label="", value="", norm=0.0, bipolar=False, quantized=False, disabled=True)
    enabled = bool(getattr(param, "is_enabled", True))
    return dict(
        automation=int(getattr(param, "automation_state", 0) or 0), label=name(param),
        value=format_fn(param)[:32] if enabled else "Disabled",
        norm=round(param_norm(param), 4),
        bipolar=param_bipolar(param),
        quantized=bool(getattr(param, "is_quantized", False)),
        disabled=not enabled,
    )


class Pages:
    nudge_studio = staticmethod(nudge)
    modes = ("Drum", "Arrange", "Mixer", "Device", "Channel", "Session", "Keys", "Chords", "Step", "Browser")
    layers = ("Volume", "Pan", "Send", "Mute", "Solo", "Arm")

    def __init__(self, highlight=None, browser=None, library_config=None, application=None, log=None, defer_loads=False):
        self.places = Places(browser, library_config, application, log=log, defer_loads=defer_loads)
        self.arrange = ArrangePage()
        self.performance_mode = "Drum"
        self.looper_bars = 2
        self.steps = Steps()
        self.studio = Studio()
        from .looping import Looper
        self.quantize_event_clip = Looper().quantize
        self.launcher = Launcher()
        self.song_pads = SongPads()
        self.key = KeyState()   # One key for Keys, Chords and transpose.
        self.keys = Keys(self.key)
        self.chords = Chords(self.key)
        self.highlight = highlight
        self.ring = None
        self.mode = "Drum"
        self._pad_mode = "Drum"
        self.offset = 0
        self.returns = False
        self.layer = 0
        self.send = 0
        self.device_bank = 0
        self.locked_device = None
        self.rack_stack = []
        self.notice = None   # One-shot message a page sets for the host's toast.
        self.binding = None
        self.generation = 0
        self.gestures = {}
        self.formatted = []
        self.bank_cache = None
        self.sound = Sound()
        self.pigments = PigmentsControl()
        self.sound.pigments = self.pigments
        self.synth = SynthControl()
        self.sound.synth = self.synth
        self.places.swapper = self
        self.last_param = None  # (param, monotonic time) of the last Device/Mixer/Channel knob used
        self.arranger = False
        self.route_track = None
        self.group_offset = 0

    @property
    def pad_mode(self):
        return self._pad_mode

    @pad_mode.setter
    def pad_mode(self, mode):
        self._pad_mode = mode
        if mode in ("Drum", "Keys", "Chords"):
            self.performance_mode = mode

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

    def touched_param(self):
        """The parameter of the knob touched or turned most recently, on any page, for the Perform strip."""
        picks = [p for p in (self.last_param, self.sound.last_param) if p is not None]
        for param, _ in sorted(picks, key=lambda p: -p[1]):
            try:
                if getattr(param, "is_enabled", True):
                    return param
            except (AttributeError, RuntimeError, TypeError):
                continue
        return None

    def expire(self):
        self.sound.expire()
        now = time.monotonic()
        for index, (_, _, deadline) in list(self.gestures.items()):
            if now >= deadline:
                self.end(index)

    def close(self):
        self.sound.close()
        self.bank_cache = None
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

    def _active_device_container(self, song):
        """Return (devices_list, selected_or_first_device) respecting Rack drill-in."""
        track = song.view.selected_track
        while self.rack_stack:
            rack, chain_idx = self.rack_stack[-1]
            try:
                chains = list(getattr(rack, "chains", ()) or ())
                if not chains:
                    self.rack_stack.pop()
                    continue
                chain = chains[min(chain_idx, len(chains) - 1)]
                devices = list(getattr(chain, "devices", ()) or ())
                if not devices:
                    self.rack_stack.pop()
                    continue
                sel = getattr(getattr(track, "view", None), "selected_device", None)
                current = sel if sel in devices else devices[0]
                return devices, current
            except (AttributeError, RuntimeError, TypeError, ValueError):
                self.rack_stack.pop()
        devices = list(getattr(track, "devices", ()) or ())
        sel = getattr(getattr(track, "view", None), "selected_device", None)
        current = sel if (sel is not None and (not devices or sel in devices)) else next(iter(devices), None)
        return devices, current

    def device(self, song):
        if self.locked_device is not None:
            try:
                _ = self.locked_device.name
                _ = self.locked_device.parameters
                return self.locked_device
            except (AttributeError, RuntimeError, TypeError, ValueError):
                self.locked_device = None
        _, current = self._active_device_container(song)
        return current

    def toggle_device_lock(self, song):
        if self.locked_device is not None:
            self.locked_device = None
            return True
        dev = self.device(song)
        if dev is None:
            return False
        self.locked_device = dev
        return True

    def swap_prepare(self, old):
        """A device is about to be deleted: let go of its parameters, and note whether LOCK was on it."""
        for index in list(self.gestures):
            self.end(index)
        self.sound.close()
        node = self.locked_device
        for _ in range(8):
            if node is None:
                return False
            if same(node, old):
                return True
            try:
                node = getattr(node, "canonical_parent", None)
            except (AttributeError, RuntimeError, TypeError, ValueError):
                return False
        return False

    def swap_done(self, old, new, was_locked):
        """`new` replaced `old`: drop every cache that can still point at the deleted device."""
        if was_locked:
            self.locked_device = new
        self.rack_stack.clear()
        self.gestures.clear()
        self.last_param = None
        self.bank_cache = None
        self.formatted.clear()
        self.binding = None
        self.device_bank = 0
        self.sound.reset()
        self.pigments.after_swap()
        self.synth.after_swap()

    def device_bank_list(self, device):
        bound = self.pigments.banks_for(device, "device")
        if bound is None:
            bound = self.synth.banks_for(device, "device")
        if bound is not None:
            return bound
        # Resolving banks walks every plug-in parameter, and a snapshot asks several times.
        # Reuse the last result until the device or its parameter list changes.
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

    def device_parameters(self, device):
        banks = self.device_bank_list(device)
        if not banks:
            return []
        self.device_bank = max(0, min(self.device_bank, len(banks) - 1))
        return list(banks[self.device_bank][1])

    def channel_parameters(self, song):
        track = song.view.selected_track
        mixer = track.mixer_device
        sends = list(getattr(mixer, "sends", ()) or ())
        master_mixer = getattr(getattr(song, "master_track", None), "mixer_device", None)
        cue = getattr(master_mixer, "cue_volume", None) if master_mixer is not None else None
        master_vol = getattr(master_mixer, "volume", None) if master_mixer is not None else None
        return [
            getattr(mixer, "volume", None),
            getattr(mixer, "panning", None),
            sends[0] if len(sends) > 0 else None,
            sends[1] if len(sends) > 1 else None,
            sends[2] if len(sends) > 2 else None,
            sends[3] if len(sends) > 3 else None,
            cue,
            master_vol,
        ]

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
        if self.mode == "Channel":
            track = song.view.selected_track
            params = self.channel_parameters(song)
            self.bind((self.mode, track, tuple(params)))
            self.set_ring(None)
            return [track], params
        device = self.device(song)
        params = self.device_parameters(device)
        self.bind((self.mode, song.view.selected_track, device, self.device_bank, bool(self.locked_device), len(self.rack_stack), tuple(params)))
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
        if len(self.formatted) >= 24:
            self.formatted.pop(0)
        self.formatted.append((param, value, text))
        return text

    @staticmethod
    def meter(track):
        return max(0, min(8, round(float(getattr(track, "output_meter_level", 0)) * 8))) if track.has_audio_output else 0

    def snapshot(self, song):
        mode = self.mode
        if mode == "Channel" and self.studio.kind:
            return self.studio.snapshot(self,song)
        if mode == "Arrange":
            return self.arrange.snapshot(self, song)
        if mode == "Browser":
            return self.places.snapshot(self, song)
        if mode == "Step":
            return self.steps.snapshot(self, song)
        if mode == "Session":
            if self.song_pads.kind:
                return self.song_pads.snapshot(self, song)
            return self.launcher.snapshot(self, song)
        if mode == "Keys":
            return self.keys.snapshot(self, song)
        if mode == "Chords":
            return self.chords.snapshot(self, song)
        if mode == "Drum":
            return dict(mode=mode, generation=self.generation)
        strips, params = self.channel_state(song)
        rows = []
        if mode == "Mixer":
            layer = self.layers[self.layer]
            title = "Returns" if self.returns else "Mixer"
            send_name = name(song.return_tracks[self.send]) if self.send < len(song.return_tracks) else "Send"
            subtitle = ("Send " + send_name) if layer == "Send" else layer
            for track, param in zip(strips, params):
                if param is not None:
                    value = self.format_value(param) if param.is_enabled else "Disabled"
                    norm = round(param_norm(param), 4)
                    bipolar = (self.layer == 1) or param_bipolar(param)
                elif layer in ("Mute", "Solo", "Arm") and self.switch_available(song, track):
                    value = "On" if getattr(track, layer.lower()) else "Off"
                    norm = 1.0 if getattr(track, layer.lower()) else 0.0
                    bipolar = False
                else:
                    value = "—"
                    norm = 0.0
                    bipolar = False
                meter = self.meter(track)
                rows.append(dict(
                    automation=int(getattr(param, "automation_state", 0) or 0), label=name(track),
                    value=str(value)[:32],
                    selected=track == song.view.selected_track,
                    meter=meter,
                    norm=norm,
                    bipolar=bipolar,
                    color=int(getattr(track, "color", 0) or 0),
                    mute=bool(getattr(track, "mute", False)),
                    solo=bool(getattr(track, "solo", False)),
                    arm=bool(getattr(track, "arm", False)),
                    canArm=bool(getattr(track, "can_be_armed", False)),
                ))
            active = [self.layer] if self.layer < 3 else []
            if self.returns:
                active.append(3)
            return dict(
                mode=mode, generation=self.generation, title=title, subtitle=subtitle, rows=rows, footer="",
                banks=list(self.layers), activeBank=self.layer,
                softLabels=["Volume", "Pan", send_name[:12] if self.layer == 2 else "Sends", "Returns", "", "", "New audio", "New MIDI · " + group_slot(len(getattr(song, "visible_tracks", getattr(song, "tracks", ()))))],
                softActive=active,
            )
        if mode == "Channel":
            track = strips[0]
            labels = ["Volume", "Pan", "Send A", "Send B", "Send C", "Send D", "Cue Vol", "Master"]
            return_tracks = list(getattr(song, "return_tracks", ()) or ())
            for i in range(min(4, len(return_tracks))):
                labels[2 + i] = name(return_tracks[i])[:14]
            for lbl, param in zip(labels, params):
                row = _row_from_param(param, self.format_value)
                row["label"] = lbl
                rows.append(row)
            mute_on = bool(getattr(track, "mute", False))
            solo_on = bool(getattr(track, "solo", False))
            arm_on = bool(getattr(track, "arm", False))
            monitor = ("Monitor: In", "Monitor: Auto", "Monitor: Off")
            monitor_state = int(getattr(track, "current_monitoring_state", 1) or 0)
            soft_labels = ["Mute", "Solo", "Arm", monitor[monitor_state] if 0 <= monitor_state < 3 else "Monitor",
                           "Prev track", "Next track", "Device", "Lock"]
            active = [i for i, on in enumerate((mute_on, solo_on, arm_on)) if on] + ([7] if self.locked_device else [])
            return dict(
                mode=mode, generation=self.generation,
                title=name(track), subtitle="Channel",
                rows=rows,
                softLabels=soft_labels,
                softActive=active,
                softKeys=[i for i in range(8)],
                footer="Sends and cue",
            )
        # Device mode (with Push2 / v3 / Pigments curated banks!)
        device = self.device(song)
        banks = self.device_bank_list(device)
        bank_names = [b[0] for b in banks]
        devices, _ = self._active_device_container(song)
        chain_names = [name(d)[:16] for d in devices[:8]]
        active_dev = devices.index(device) if device in devices else 0
        title = (name(device) if device else "No Device")
        rows = [_row_from_param(p, self.format_value) for p in params]
        # Window of up to 8 bank tabs aligned to Screen Buttons D1-D8
        win = (self.device_bank // 8) * 8
        visible_banks = bank_names[win:win + 8]
        soft_labels = list(visible_banks)
        if self.rack_stack and len(soft_labels) < 8:
            while len(soft_labels) < 7:
                soft_labels.append("")
            soft_labels.append("Exit rack")
        if is_unconfigured_pigments(device):
            footer = "Unconfigured VST3 · Right-click Pigments -> Save as Default Config"
        else:
            footer = ""
        return dict(
            mode=mode,
            generation=self.generation,
            title=title,
            rows=rows,
            banks=bank_names,
            activeBank=self.device_bank,
            softLabels=soft_labels,
            softActive=[self.device_bank - win] if 0 <= self.device_bank - win < len(visible_banks) else [],
            softKeys=[i for i, lbl in enumerate(soft_labels) if lbl],
            workspace="Effect" if getattr(device, "class_name", "") in EFFECT_CONTROLS else None,
            deviceChain=chain_names,
            activeDevice=active_dev,
            deviceLocked=self.locked_device is not None,
            inRack=bool(self.rack_stack),
            canDrillIn=bool(device is not None and getattr(device, "can_have_chains", False) and getattr(device, "chains", None)),
            footer=footer,
        )

    def switch_available(self, song, track):
        return self.layer in (3, 4) and track != song.master_track or self.layer == 5 and track.can_be_armed

    def apply(self, cmd, song):
        action = cmd["action"]
        if action == "page.mode":
            mode = cmd.get("mode")
            if mode not in self.modes:
                return False
            workspace = cmd.get("workspace", "") if mode == "Session" else ""
            if workspace not in ("", "Sections", "Patterns"):
                return False
            tool = cmd.get("workspace", "") if mode == "Channel" else ""
            if tool and tool not in Studio.kinds:
                return False
            if mode != self.mode or workspace != self.song_pads.kind or tool != self.studio.kind:
                self.studio.open(tool,self)
                self.song_pads.open(workspace)
                self.close()
                self.mode = mode
                self.generation += 1
            if mode in ("Arrange","Channel") and self.pad_mode in ("Session", "Step"):
                self.pad_mode = self.performance_mode
            if mode in ("Drum", "Keys", "Chords", "Step", "Session"):
                self.pad_mode = mode
            return True
        if action == "page.padMode":
            pmode = cmd.get("mode")
            if pmode not in ("Drum", "Keys", "Chords", "Step", "Session"):
                return False
            self.pad_mode = pmode
            if pmode in ("Step", "Session"):
                if self.mode != pmode:
                    self.close()
                    self.mode = pmode
                    self.generation += 1
            return True
        if self.mode == "Channel" and self.studio.kind:
            return self.studio.apply(self,song,cmd)
        if self.mode == "Arrange":
            return self.arrange.apply(self, song, cmd)
        if self.mode == "Browser":
            return self.places.apply(self, song, cmd)
        if self.mode == "Step":
            return self.steps.apply(self, song, cmd)
        if self.mode == "Session":
            if self.song_pads.kind:
                return self.song_pads.apply(self, song, cmd)
            return self.launcher.apply(self, song, cmd)
        if self.mode == "Keys":
            return self.keys.apply(self, song, cmd)
        if self.mode == "Chords":
            return self.chords.apply(self, song, cmd)
        if self.mode not in ("Mixer", "Device", "Channel"):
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
            elif self.mode == "Channel":
                tracks = list(getattr(song, "visible_tracks", ()) or ())
                if tracks and song.view.selected_track in tracks:
                    idx = tracks.index(song.view.selected_track)
                    song.view.selected_track = tracks[max(0, min(len(tracks) - 1, idx + step))]
            else:
                self.device_bank = max(0, self.device_bank + step)
            return True
        if action == "page.axis":
            if self.mode == "Mixer":
                if cmd.get("axis") == "vertical":
                    self.send = max(0, min(len(song.return_tracks) - 1, self.send + step))
                else:
                    self.layer = (self.layer + step) % len(self.layers)
            elif self.mode == "Channel":
                tracks = list(getattr(song, "visible_tracks", ()) or ())
                if tracks and song.view.selected_track in tracks:
                    idx = tracks.index(song.view.selected_track)
                    song.view.selected_track = tracks[max(0, min(len(tracks) - 1, idx + step))]
            else:
                if cmd.get("axis") == "vertical":
                    banks = self.device_bank_list(self.device(song))
                    if banks:
                        self.device_bank = max(0, min(len(banks) - 1, self.device_bank + step))
                else:
                    if self.locked_device is not None:
                        self.locked_device = None
                    devices, current = self._active_device_container(song)
                    if devices:
                        index = devices.index(current) if current in devices else 0
                        song.view.select_device(devices[max(0, min(len(devices) - 1, index + step))])
                        self.device_bank = 0
            return True
        if action == "page.push":
            if self.mode == "Mixer":
                self.returns = not self.returns
                self.offset = 0
                return True
            if self.mode == "Device":
                if cmd.get("fine") is True and self.rack_stack:
                    self.rack_stack.pop()
                    self.device_bank = 0
                    return True
                dev = self.device(song)
                if dev is not None and getattr(dev, "can_have_chains", False) and getattr(dev, "chains", None):
                    chains = list(dev.chains)
                    if chains and getattr(chains[0], "devices", None):
                        self.rack_stack.append((dev, 0))
                        self.device_bank = 0
                        try:
                            song.view.select_device(chains[0].devices[0])
                        except (AttributeError, RuntimeError, TypeError):
                            pass
                        return True
                elif self.rack_stack:
                    self.rack_stack.pop()
                    self.device_bank = 0
                    return True
            return False
        index = cmd.get("index")
        if self.mode == "Device" and action == "page.soft" and type(index) is int and 0 <= index < 8:
            banks = self.device_bank_list(self.device(song))
            win = (self.device_bank // 8) * 8
            if index == 7 and self.rack_stack and win + index >= len(banks):
                self.rack_stack.pop()
                self.device_bank = 0
                return True
            target_bank = win + index
            if 0 <= target_bank < len(banks):
                self.device_bank = target_bank
                return True
            return False
        if self.mode == "Channel" and action == "page.soft" and type(index) is int and 0 <= index < 8:
            track = song.view.selected_track
            if index == 0 and track != getattr(song, "master_track", None):
                track.mute = not track.mute
                return True
            if index == 1 and track != getattr(song, "master_track", None):
                track.solo = not track.solo
                return True
            if index == 2 and getattr(track, "can_be_armed", False):
                track.arm = not track.arm
                return True
            if index == 3 and hasattr(track, "current_monitoring_state"):
                track.current_monitoring_state = (int(track.current_monitoring_state) + 1) % 3
                return True
            if index in (4, 5):
                tracks = list(getattr(song, "visible_tracks", ()) or ())
                if tracks and track in tracks:
                    pos = tracks.index(track)
                    song.view.selected_track = tracks[max(0, min(len(tracks) - 1, pos + (-1 if index == 4 else 1)))]
                    return True
            if index == 6:
                self.mode = "Device"
                self.generation += 1
                return True
            if index == 7:
                return self.toggle_device_lock(song)
            return False
        if self.mode == "Mixer" and action == "page.soft":
            # D1 Volume, D2 Pan, D3 Sends (again: next send), D4 Returns.
            if index in (0, 1):
                self.layer = index
            elif index == 2:
                sends = len(getattr(song, "return_tracks", ()) or ())
                if self.layer == 2 and sends:
                    self.send = (self.send + 1) % sends
                self.layer = 2
            elif index == 3:
                self.returns = not self.returns
                self.offset = 0
            else:
                return False
            return True
        if type(index) is not int or not 0 <= index < len(params):
            return False
        param = params[index]
        token = cmd.get("gesture")
        touch = self.gestures.get(index)
        if action == "page.touch" and token:
            self.end(index)
            self.gestures[index] = (token, None, time.monotonic() + 0.75)
            if param is not None:
                self.last_param = (param, time.monotonic())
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
            self.last_param = (param, time.monotonic())
            if touch and token and touch[1] is None:
                param.begin_gesture()
                self.gestures[index] = (token, param, time.monotonic() + 0.75)
            return nudge(param, step, cmd.get("fine") is True)
        return False
