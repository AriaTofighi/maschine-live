"""Context editors sharing Channel's eight knobs, with generation-bound Live targets."""

from . import arrangement
from .events import Events, clamp
from .automation_pass import AutomationPass
from .param_io import same
from .banks import param_norm
from .step import undo_step
from .drums import visible_rack
from .clip_view import PlayheadAnchor

ROUTES = ("input_routing_type", "input_routing_channel", "output_routing_type", "output_routing_channel")
NAMES = ("Drums", "Kick", "Bass", "Keys", "Lead", "Pad", "Vocal", "FX", "Resample")
EFFECTS = ("EQ Eight", "Auto Filter", "Compressor", "Delay", "Echo", "Reverb", "Roar")


def target(song, arranger):
    if arranger:
        return arrangement.timeline_target(song)
    slot = song.view.highlighted_clip_slot
    return (
        slot.clip
        if slot and slot.has_clip and slot in getattr(song.view.selected_track, "clip_slots", ())
        else None
    )


def cycle(obj, key, delta):
    options = list(getattr(obj, "available_" + key + "s", ()))
    if not options:
        return "Routing unavailable"
    current = getattr(obj, key)
    idx = next((i for i, x in enumerate(options) if x.display_name == current.display_name), 0)
    setattr(obj, key, options[(idx + delta) % len(options)])


def parameters(track):
    m = track.mixer_device
    return [m.volume, m.panning, *m.sends]


class Studio:
    kinds = ("Events", "Automation", "Routing", "Sampling", "Lock", "Chain", "Slices", "Pads")

    def __init__(self):
        self.kind = ""
        self.events = Events()
        self.automation_pass = None
        self.preview = False
        self.name = self.fx = self.cursor = 0
        self.sample = None
        self.saved = [None, None]
        self.mix = 0
        self.scope = False
        self.param = None
        self.wave = False
        self.morph = None
        self.bars = 4
        self.anchor = PlayheadAnchor()

    def open(self, kind, pages):
        self.stop_pass()
        self.kind = kind
        if kind != "Automation":
            self.param = None
        self.preview = False
        self.wave = kind == "Slices"
        if kind == "Automation":
            self.param = pages.touched_param()

    def bind(self, pages, song):
        t = song.view.selected_track
        # Arrangement passes target a parameter even over empty time. Crossing a
        # clip boundary must not invalidate the Stop or Arm buttons.
        needs_clip = self.kind in ("Events", "Sampling") or (self.kind == "Automation" and not pages.arranger)
        c = target(song, pages.arranger) if needs_clip else None
        device = getattr(t.view, "selected_device", None)
        rack = visible_rack(t.devices)
        pad = rack.view.selected_drum_pad if rack else None
        chain = pad.chains[0] if pad and pad.chains else None
        if chain and self.kind == "Slices":
            device = next((d for d in chain.devices if d.class_name == "OriginalSimpler"), device)
        sample = (
            getattr(device, "sample", None)
            if getattr(device, "class_name", "") == "OriginalSimpler"
            else None
        )
        if not same(sample, self.sample):
            self.sample = sample
            self.cursor = int(sample.start_marker) if sample else 0
        if self.param is not None and not same(self.param, pages.touched_param()):
            try:
                _ = self.param.name
            except arrangement.LIVE_ERRORS:
                self.param = None
        pages.bind(("Studio", self.kind, t, c, device, pad, chain, sample, self.param, pages.arranger))
        return t, c, device, sample, pad, chain

    def snapshot(self, pages, song):
        t, c, dev, sample, pad, chain = self.bind(pages, song)
        k = self.kind
        header = t.name
        active = []
        data = []
        picture = None
        file_path = None
        if k in ("Events", "Automation"):
            buttons, data, header = self.events.render(c, self.param, k == "Automation")
            if k == "Automation" and pages.arranger:
                buttons = ["⇧ Ramp", "⇧ Flat", "Reverse", "Stop pass", "Re-enable", "Arm", "", "Events"]
                data[0] = ("Start", "Now")
                if self.automation_pass:
                    active.append(3)
                if song.session_automation_record:
                    active.append(5)
            if k == "Events":
                if self.preview:
                    buttons[7] = "Controls"
                if c and c.looping:
                    active.append(6 if c.is_midi_clip else 0)
                if c and not c.is_midi_clip and c.warping:
                    active.append(1)
            elif song.session_automation_record:
                active.append(5)
        elif k in ("Routing", "Sampling"):
            buttons = (
                ["New audio", "Resample", "External", "Arm", "Record", "Events", "Slices", "Routing"]
                if k == "Sampling"
                else ["Fold", "Parent", "Rename", "Arm", "Mute", "Solo", "Chain", "Pads"]
            )
            for key in ROUTES:
                data.append(
                    (
                        key.replace("_routing_", " ").title(),
                        getattr(getattr(t, key, None), "display_name", "—"),
                    )
                )
            data += [
                (
                    "Monitor",
                    ("In", "Auto", "Off")[int(t.current_monitoring_state)] if t.can_be_armed else "—",
                ),
                ("Name", NAMES[self.name]),
                ("Color", getattr(t, "color_index", "—")),
                ("Level", str(t.mixer_device.volume)),
            ]
            if getattr(t, "arm", False):
                active.append(3)
            if k == "Sampling" and c:
                header = c.name or "Audio clip"
                buttons[5] = "Simpler" if c.is_audio_clip else "Events"
        elif k == "Slices":
            buttons = ["Slice mode", "Insert", "Remove", "Crop", "Reverse", "To rack", "Pads", "Sampling"]
            if sample:
                if self.wave:
                    file_path = sample.file_path
                    picture = [
                        x / max(1, sample.length)
                        for x in (
                            self.cursor,
                            sample.start_marker,
                            sample.end_marker,
                            *list(sample.slices)[:96],
                        )
                    ]
                data = [
                    ("Start", sample.start_marker),
                    ("End", sample.end_marker),
                    ("Cursor", self.cursor),
                    ("Slices", len(sample.slices)),
                    ("Sensitivity", "%.0f%%" % (100 * sample.slicing_sensitivity)),
                    ("Style", sample.slicing_style),
                ]
            else:
                header = "Select a loaded Simpler"
        elif k == "Pads":
            buttons = ["Mute", "Solo", "Swap", "Slices", "Prev", "Next", "Chain", "Routing"]
            header = pad.name if pad else "Select a Drum Rack"
            if chain:
                data = [("Choke", getattr(chain, "choke_group", "—"))] + [
                    (p.name, str(p)) for p in parameters(chain)[:7]
                ]
            if pad:
                active = [i for i, on in enumerate((pad.mute, pad.solo)) if on]
        elif k == "Chain":
            buttons = ["Previous", "Next", "Bypass", "Left", "Right", "Insert FX", "Fold", "Routing"]
            header = dev.name if dev else "No device"
            data = [("Add effect", EFFECTS[self.fx])] + [
                (p.name, str(p)) for p in list(getattr(dev, "parameters", ()))[1:8]
            ]
        else:
            buttons = [
                "Store A",
                "Recall A",
                "Store B",
                "Recall B",
                "→ A",
                "→ B",
                "All tracks" if self.scope else "Track",
                "Cancel",
            ]
            active = [2 * i for i, s in enumerate(self.saved) if s]
            data = (
                [("Scope", "All" if self.scope else t.name), ("Bars", self.bars)]
                + [("", "")] * 5
                + [("Morph", "%d%%" % self.mix)]
            )
        rows = [
            dict(label=str(label)[:18], value=str(value)[:28], norm=0.0, disabled=not label)
            for label, value in data
        ]
        if k == "Automation":
            picture = [self.events.a, self.events.b, self.events.count]
            if c and self.param and not c.is_arrangement_clip:
                try:
                    from .clip_ops import bounds

                    lo, hi = bounds(c)
                    env = c.automation_envelope(self.param)
                    if env is not None and self.param.max > self.param.min:
                        # At a step boundary Live can still report the preceding value.
                        # Read the midpoint of each displayed interval instead.
                        width = self.param.max - self.param.min
                        interval = (hi - lo) / 64
                        picture += [
                            round(
                                clamp(
                                    (env.value_at_time(lo + interval * (i + 0.5)) - self.param.min) / width,
                                    0,
                                    1,
                                ),
                                4,
                            )
                            for i in range(64)
                        ]
                except arrangement.LIVE_ERRORS:
                    pass
        if k in ("Sampling", "Routing"):
            rows[7]["norm"] = param_norm(t.mixer_device.volume)
            rows[5]["norm"] = self.name / (len(NAMES) - 1)
        if k == "Pads" and chain:
            rows[0]["norm"] = getattr(chain, "choke_group", 0) / 16
            for row, p in zip(rows[1:], parameters(chain)):
                row.update(norm=param_norm(p), automation=int(getattr(p, "automation_state", 0)))
        if k == "Lock":
            picture = [self.mix / 100]
        if k == "Chain" and dev:
            for row, p in zip(rows[1:], list(dev.parameters)[1:]):
                row.update(norm=param_norm(p), automation=int(getattr(p, "automation_state", 0)))
        if k == "Events" and c and c.is_midi_clip:
            notes = self.events.selection
            if notes:
                lo, hi = (c.loop_start, c.loop_end) if c.looping else (0, c.length)
                ids = {n.note_id for n in notes}
                all_notes = self.events.all_notes
                low = min(n.pitch for n in all_notes)
                high = max(low + 6, max(n.pitch for n in all_notes))
                picture = [
                    x
                    for n in all_notes[:256]
                    for x in (
                        round((n.start_time - lo) / (hi - lo), 5),
                        round(n.duration / (hi - lo), 5),
                        round((n.pitch - low) / (high - low), 4),
                        int(n.note_id in ids),
                    )
                ]
        clock = None
        if k == "Events":
            clock = self.playhead_clock(song, c)
        elif k == "Automation" and picture and len(picture) > 3:
            clock = self.playhead_clock(song, c, allow_audio=True)
        return dict(
            mode="Channel",
            workspace=k,
            playheadClock=clock,
            title=k,
            subtitle=str(header)[:30],
            footer=("Writing pass" if self.automation_pass else "Arrangement pass" if pages.arranger
                    else "Session envelope" if len(picture) > 3 else "Ramp preview")
            if k == "Automation"
            else str(header)[:36],
            softLabels=buttons,
            softActive=active,
            softKeys=[i for i, x in enumerate(buttons) if x],
            rows=rows,
            localFile=file_path,
            picture=picture,
            generation=pages.generation,
            preview="clip" if self.preview else None,
        )

    def apply(self, pages, song, cmd):
        t, c, dev, sample, pad, chain = self.bind(pages, song)
        if cmd.get("generation") != pages.generation:
            return False
        action = cmd["action"]
        if action in ("page.touch", "page.held", "page.release"):
            return True
        if action == "page.axis":
            cmd = self.encoder(pages, song, t, c, pad, cmd)
            if cmd is None:
                return False
            if cmd is True:
                return True
            action = cmd["action"]
        i = cmd.get("index")
        d = cmd.get("delta", 0) if action == "page.nudge" else 0
        if (
            action not in ("page.soft", "page.nudge")
            or type(i) != int
            or not 0 <= i < 8
            or type(d) != int
            or abs(d) > 1024
        ):
            return False
        if action == "page.nudge" and not d:
            return False
        fine = cmd.get("fine") is True
        k = self.kind
        try:
            if k in ("Events", "Automation"):
                if k == "Automation" and pages.arranger and ((d and i == 0) or (not d and i == 6)):
                    return False
                if k == "Automation" and pages.arranger and not d and i in (0, 1, 3):
                    if i == 3:
                        self.stop_pass()
                        pages.notice = "Pass stopped"
                        return True
                    if not fine:
                        raise ValueError("SHIFT + D1/D2 during Arrangement recording")
                    if self.automation_pass or self.morph:
                        raise ValueError("Finish the current pass or morph first")
                    self.automation_pass = AutomationPass(song, self.param, self.events, flat=i == 1)
                    pages.notice = "Writing " + self.param.name
                    return True
                if not d and i == 7:
                    if k == "Events":
                        self.preview = not self.preview
                    else:
                        self.open("Events", pages)
                else:
                    self.preview = False
                    pages.notice = self.events.apply(
                        pages, song, c, self.param, k == "Automation", i, d, fine
                    )
            elif k == "Lock":
                self.lock(song, t, i, d)
            elif k in ("Routing", "Sampling"):
                if d:
                    if i < 4:
                        pages.notice = cycle(t, ROUTES[i], d)
                    elif i == 4 and t.can_be_armed:
                        t.current_monitoring_state = (t.current_monitoring_state + d) % 3
                    elif i == 5:
                        self.name = (self.name + d) % len(NAMES)
                    elif i == 6:
                        t.color_index = (t.color_index + d) % 70
                    elif i == 7:
                        pages.nudge_studio(t.mixer_device.volume, d, fine)
                elif i == 3 and t.can_be_armed:
                    t.arm = not t.arm
                elif k == "Sampling":
                    if i == 0:
                        song.create_audio_track(-1)
                        song.view.selected_track = song.tracks[-1]
                    elif i in (1, 2):
                        key = ("Resampling", "Ext. In")[i - 1]
                        src = next(
                            (x for x in t.available_input_routing_types if x.display_name == key), None
                        )
                        if not t.has_audio_input or not src:
                            raise ValueError("Select an audio track with " + key)
                        t.current_monitoring_state = 2
                        t.input_routing_type = src
                    elif i == 4:
                        if not t.has_audio_input or not t.arm:
                            raise ValueError("Arm an audio track first")
                        if (
                            pages.arranger
                            and not song.record_mode
                            and any(other != t and getattr(other, "arm", False) for other in song.tracks)
                        ):
                            raise ValueError("Disarm other tracks before sampling")
                        if pages.arranger:
                            _, pages.notice = arrangement.record(song, 0, False)
                        else:
                            slot = song.view.highlighted_clip_slot
                            if slot not in t.clip_slots or (slot.has_clip and not slot.clip.is_recording):
                                raise ValueError("Select an empty audio slot")
                            slot.fire()
                    elif i == 5:
                        if c and c.is_audio_clip:
                            pages.notice = self.events.apply(pages, song, c, None, False, 3, 0, False)
                            if not pages.notice:
                                self.open("Slices", pages)
                        else:
                            self.open("Events", pages)
                    elif i in (6, 7):
                        self.open(("Slices", "Routing")[i - 6], pages)
                elif i == 0 and t.is_foldable:
                    t.fold_state = not t.fold_state
                elif i == 1 and t.is_grouped:
                    song.view.selected_track = t.group_track
                elif i == 2:
                    t.name = NAMES[self.name]
                elif i == 4:
                    t.mute = not t.mute
                elif i == 5:
                    t.solo = not t.solo
                elif i in (6, 7):
                    self.open(("Chain", "Pads")[i - 6], pages)
            elif k == "Chain":
                devices = list(t.devices)
                if d:
                    if i == 0:
                        self.fx = (self.fx + d) % len(EFFECTS)
                    elif dev and i < len(dev.parameters):
                        pages.nudge_studio(dev.parameters[i], d, fine)
                elif i == 7:
                    self.open("Routing", pages)
                elif i == 5:
                    t.insert_device(EFFECTS[self.fx])
                elif dev in devices:
                    j = devices.index(dev)
                    if i < 2:
                        song.view.select_device(devices[(j + 2 * i - 1) % len(devices)])
                    elif i == 2:
                        dev.parameters[0].value = 1 - int(dev.parameters[0].value)
                    elif i in (3, 4) and 0 <= j + (1 if i == 4 else -1) < len(devices):
                        song.move_device(dev, t, j + 2 if i == 4 else j - 1)
                    elif i == 6:
                        dev.view.is_collapsed = not dev.view.is_collapsed
            elif k == "Slices":
                if not d and i >= 6:
                    self.open(("Pads", "Sampling")[i - 6], pages)
                elif not sample:
                    raise ValueError("Select a loaded Simpler")
                elif d:
                    step = max(1, sample.length // (8192 if fine else 256)) * d
                    if i == 0:
                        sample.start_marker = clamp(sample.start_marker + step, 0, sample.end_marker - 1)
                    if i == 1:
                        sample.end_marker = clamp(
                            sample.end_marker + step, sample.start_marker + 1, sample.length
                        )
                    if i == 2:
                        self.cursor = clamp(self.cursor + step, 0, sample.length - 1)
                    if i == 4:
                        sample.slicing_sensitivity = clamp(sample.slicing_sensitivity + d / 100, 0, 1)
                    if i == 5:
                        sample.slicing_style = (int(sample.slicing_style) + d) % 4
                elif i == 0:
                    dev.playback_mode = 2
                elif i == 1:
                    sample.insert_slice(self.cursor)
                elif i == 2 and len(sample.slices) > 1:
                    sample.remove_slice(min(sample.slices[1:], key=lambda x: abs(x - self.cursor)))
                elif i in (3, 4):
                    method = ("crop", "reverse")[i - 3]
                    (getattr(dev, method, None) or getattr(sample, method))()
                elif i == 5:
                    import Live

                    Live.Conversions.sliced_simpler_to_drum_rack(song, dev)
            elif k == "Pads":
                if not d and i >= 6:
                    self.open(("Chain", "Routing")[i - 6], pages)
                elif not pad:
                    raise ValueError("Select a Drum Rack")
                elif d and chain:
                    if i == 0:
                        chain.choke_group = clamp(chain.choke_group + d, 0, 16)
                    elif i <= len(parameters(chain)):
                        pages.nudge_studio(parameters(chain)[i - 1], d, fine)
                elif not d:
                    if i == 0:
                        pad.mute = not pad.mute
                    if i == 1:
                        pad.solo = not pad.solo
                    if i == 2:
                        app = pages.places.application()
                        if not chain or not chain.devices:
                            raise ValueError("Select a loaded drum pad")
                        inst = chain.devices[0]
                        if app.view.browse_mode:
                            app.view.toggle_browse()
                        rack = visible_rack(t.devices)
                        try:
                            rack.view.is_showing_chain_devices = True
                            rack.view.selected_chain = chain
                        except arrangement.LIVE_ERRORS:
                            pass
                        app.view.show_view("Detail/DeviceChain")
                        song.view.select_device(inst)
                        pages.apply(dict(action="page.mode", mode="Browser"), song)
                        pages.places.start_pad_swap(t, pad, inst)
                        pages.notice = "Choose a sample for " + pad.name
                    if i == 3:
                        self.open("Slices", pages)
                    if i in (4, 5):
                        rack = visible_rack(t.devices)
                        rack.view.selected_drum_pad = rack.drum_pads[clamp(pad.note + 2 * i - 9, 0, 127)]
            return True
        except arrangement.LIVE_ERRORS as err:
            pages.notice = str(err)[:70] or "Live refused the edit"
            return False

    def playhead_clock(self, song, clip, *, allow_audio=False):
        """Where the edited clip is playing, in beats from the start of what Events/Automation draws."""
        if clip is None or (not allow_audio and not getattr(clip, "is_midi_clip", False)):
            return None
        try:
            lo, hi = (clip.loop_start, clip.loop_end) if clip.looping else (0.0, clip.length)
            lo, hi = float(lo), float(hi)
            if hi <= lo:
                return None
            recording = bool(getattr(clip, "is_recording", False) or getattr(clip, "is_overdubbing", False))
            playing = bool(song.is_playing and (getattr(clip, "is_playing", False) or recording))
            span = hi - lo
            pos = float(getattr(clip, "playing_position", lo) or lo) - lo
            beat = (max(0.0, pos) % span) if playing else 0.0
            tempo = float(song.tempo)
        except (AttributeError, RuntimeError, TypeError, ValueError):
            return None
        data = dict(self.anchor.read((clip, lo, hi), round(beat, 4), playing, tempo, wrap=span))
        data["length"] = span
        return data

    # The 4-D encoder's turn: the knob that picks from a list or moves a cursor on this page.
    ENCODER_KNOB = {"Events": 0, "Chain": 0, "Slices": 2}

    def encoder(self, pages, song, t, c, pad, cmd):
        """Turn the encoder into that knob's nudge (Pads steps the selected pad). None: no job here."""
        d = cmd.get("delta")
        if cmd.get("axis") != "horizontal" or cmd.get("tilt") or type(d) is not int or not d or abs(d) > 64:
            return None
        if self.kind == "Pads":
            rack = visible_rack(getattr(t, "devices", ()) or ())
            if rack is None or pad is None:
                return None
            pads = sorted(rack.visible_drum_pads, key=lambda p: p.note)
            index = pads.index(pad) if pad in pads else 0
            rack.view.selected_drum_pad = pads[clamp(index + d, 0, len(pads) - 1)]
            return True
        knob = self.ENCODER_KNOB.get(self.kind)
        if knob is None or (self.kind == "Events" and (c is None or not c.is_midi_clip or self.events.markers)):
            return None
        return dict(cmd, action="page.nudge", index=knob, delta=d)

    def lock(self, song, t, i, d):
        if d:
            if i == 1:
                self.bars = clamp(self.bars + d, 1, 32)
            if i == 7:
                self.morph = None
                self.blend(song, clamp(self.mix + d, 0, 100))
            return
        self.morph = None
        if i == 6:
            self.scope = not self.scope
            self.saved = [None, None]
        elif i < 4 and i % 2 == 0:
            tracks = list(song.tracks) if self.scope else [t]
            self.mix = (i // 2) * 100
            self.saved[i // 2] = [
                (track, track.mute, track.solo, [(p, p.value) for p in parameters(track) if p.is_enabled])
                for track in tracks
            ]
        elif i < 4:
            state = self.saved[i // 2]
            if not state:
                raise ValueError("Store first")
            with undo_step(song):
                for track, mute, solo, params in state:
                    track.mute, track.solo = mute, solo
                    for p, v in params:
                        if p.is_enabled:
                            p.value = v
            self.mix = (i // 2) * 100
        elif i < 6:
            if not all(self.saved):
                raise ValueError("Store both snapshots")
            self.progress = 0.0
            self.morph = (
                song.current_song_time,
                self.mix,
                (i - 4) * 100,
                self.bars * arrangement.bar_length(song),
            )

    def blend(self, song, mix):
        a, b = self.saved
        if not a or not b or len(a) != len(b) or any(not same(x[0], y[0]) for x, y in zip(a, b)):
            raise ValueError("Store A and B on the same tracks")
        for x, y in zip(a, b):
            for (p, v), (q, w) in zip(x[3], y[3]):
                if same(p, q) and p.is_enabled:
                    p.value = v + (w - v) * mix / 100
            track, mute, solo, _ = x if mix < 50 else y
            if track.mute != mute:
                track.mute = mute
            if track.solo != solo:
                track.solo = solo
        self.mix = mix

    def stop_pass(self):
        if self.automation_pass:
            self.automation_pass.close()
            self.automation_pass = None

    def tick(self, song):
        if self.automation_pass:
            try:
                if not self.automation_pass.advance(song):
                    self.stop_pass()
            except arrangement.LIVE_ERRORS:
                self.stop_pass()
        if self.morph and song.is_playing:
            start, a, b, length = self.morph
            now = song.current_song_time
            elapsed = now - start
            if elapsed < 0 and song.loop:
                elapsed += song.loop_length
            if elapsed < 0:
                self.morph = None
                return
            self.progress += elapsed
            self.morph = (now, a, b, length)
            f = clamp(self.progress / length, 0, 1)
            try:
                value = round(a + (b - a) * f)
                if self.mix != value:
                    self.blend(song, value)
                if f >= 1:
                    self.morph = None
            except arrangement.LIVE_ERRORS:
                self.morph = None
