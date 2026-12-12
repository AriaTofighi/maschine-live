"""Clip editing by Live note ID and Session automation by parameter."""

import random
from .step import undo_step, make_note
from .clip_ops import bounds
from .param_io import same


def clamp(x, lo, hi):
    return max(lo, min(hi, x))


def edit_notes(song, clip, notes, action, delta):
    if not len(notes):
        return "Select notes first"
    ordered = sorted(notes, key=lambda n: n.start_time)
    first, last = ordered[0].start_time, ordered[-1].start_time
    lo, hi = bounds(clip)
    extra = []
    if action == "Scale":
        intervals = getattr(song, "scale_intervals", ())
        pitches = [p for p in range(128) if (p - song.root_note) % 12 in intervals]
        if not pitches:
            return "Choose a scale in Live"
    for n in ordered:
        if action == "Velocity":
            n.velocity = clamp(n.velocity + delta, 1, 127)
        elif action == "Length":
            n.duration = max(1 / 128, n.duration * 2 ** (clamp(delta, -48, 48) / 12))
        elif action == "Chance":
            n.probability = clamp(n.probability + delta / 100, 0, 1)
        elif action == "Timing":
            n.start_time = clamp(n.start_time + delta / 128, lo, hi - 1 / 128)
        elif action == "Ramp":
            n.velocity = clamp(
                round(n.velocity + delta * (n.start_time - first) / max(last - first, 0.001)), 1, 127
            )
        elif action == "Humanize":
            n.velocity = clamp(n.velocity + random.randint(-5, 5), 1, 127)
            n.start_time = clamp(n.start_time + random.uniform(-0.015, 0.015), lo, hi - 1 / 128)
        elif action == "Ratchet":
            if n.duration < 1 / 64 or n.start_time + n.duration > hi:
                return "Select notes inside the loop"
            n.duration /= 2
            extra.append(
                make_note(
                    pitch=n.pitch,
                    start_time=n.start_time + n.duration,
                    duration=n.duration,
                    velocity=n.velocity,
                    probability=n.probability,
                    mute=n.mute,
                )
            )
        elif action == "Mute":
            n.mute = not n.mute
        elif action == "Scale":
            ahead = [p for p in pitches[:: 1 if delta > 0 else -1] if (p - n.pitch) * delta > 0]
            if len(ahead) < abs(delta):
                return "Pitch limit"
            n.pitch = ahead[abs(delta) - 1]
        elif action == "Transpose":
            if not 0 <= n.pitch + delta <= 127:
                return "Pitch limit"
            n.pitch += delta
        else:
            return "Unknown note edit"
    with undo_step(song):
        clip.apply_note_modifications(notes)
        if extra:
            clip.add_new_notes(tuple(extra))
    return "%s · %d notes" % (action, len(notes))


def automate(song, clip, param, start, length, a, b, count, *, spans=None):
    if clip is None or getattr(clip, "is_arrangement_clip", False):
        return "Select a Session clip"
    if param is None or not param.is_enabled or length <= 0:
        return "Touch an enabled parameter first"
    with undo_step(song):
        env = clip.automation_envelope(param) or clip.create_automation_envelope(param)
        if env is None:
            return "Parameter cannot be automated"
        if spans:
            for pos, duration in spans:
                env.insert_step(pos, duration, param.min + a * (param.max - param.min))
            return "Locked %d steps · %s" % (len(spans), param.name)
        for i in range(count):
            value = a + (b - a) * i / max(1, count - 1)
            env.insert_step(
                start + length * i / count, length / count, param.min + value * (param.max - param.min)
            )
    return "Wrote %d steps · %s" % (count, param.name)


MARKERS = ("start_marker", "end_marker", "loop_start", "loop_end")


def adjust_marker(clip, i, d, fine):
    key = MARKERS[i]
    value = max(0, getattr(clip, key) + d / (128 if fine else 16))
    other = getattr(clip, MARKERS[i ^ 1])
    if (i % 2 == 0 and value < other) or (i % 2 == 1 and value > other):
        setattr(clip, key, value)


class Events:
    def __init__(self):
        self.clip = None
        self.selection = self.all_notes = []
        self.index = self.span = 0
        self.a, self.b = 0.0, 1.0
        self.count = 16
        self.pos = 0
        self.duration = 4
        self.lane = self.markers = False

    def read(self, clip):
        if not same(clip, self.clip):
            self.clip = clip
            self.index = self.span = self.pos = 0
            self.lane = self.markers = False
        if not clip or not clip.is_midi_clip:
            return []
        lo, hi = bounds(clip)
        notes = sorted(clip.get_notes_extended(0, 128, lo, hi - lo), key=lambda n: (n.start_time, n.pitch))
        self.all_notes = notes
        self.index = min(self.index, max(0, len(notes) - 1))
        if not notes:
            return []
        if self.lane:
            return [n for n in notes if n.pitch == notes[self.index].pitch]
        return notes[self.index : self.index + self.span + 1]

    def render(self, clip, param, auto):
        self.selection = selected = self.read(clip) if not auto else []
        if auto:
            buttons = [
                "Write ramp",
                "Flat",
                "Reverse",
                "Clear lane",
                "Re-enable",
                "Arm",
                "Full loop",
                "Events",
            ]
            return (
                buttons,
                [
                    ("Start 1/16", self.pos + 1),
                    ("Steps", self.duration),
                    ("From", "%.0f%%" % (100 * self.a)),
                    ("To", "%.0f%%" % (100 * self.b)),
                    ("Resolution", self.count),
                ],
                getattr(param, "name", "Touch a knob first"),
            )
        if not clip:
            return [""] * 8, [], "Select a clip in Live"
        if clip.is_midi_clip:
            buttons = [
                "Quantize",
                "Humanize",
                "Ratchet",
                "Mute",
                "Range" if self.lane else "Pitch lane",
                "All",
                "Loop",
                "Roll",
            ]
            if self.markers:
                buttons[:6] = ["", "", "", "", "", ""]
                buttons[6] = "Notes"
                return (
                    buttons,
                    [(key.replace("_", " ").title(), round(getattr(clip, key), 4)) for key in MARKERS],
                    "Clip markers · beats",
                )
            if not selected:
                return buttons, [], "Empty MIDI clip"
            n = selected[0]
            return (
                buttons,
                [
                    ("Note", self.index + 1),
                    ("Selected", len(selected)),
                    ("Velocity", int(n.velocity)),
                    ("Length", round(n.duration, 3)),
                    ("Chance", "%.0f%%" % (100 * n.probability)),
                    ("Timing", round(n.start_time, 4)),
                    ("Ramp", "Velocity"),
                    ("Transpose", n.pitch),
                ],
                clip.name,
            )
        buttons = ["Loop", "Warp", "Mute", "Simpler", "Drum Rack", "", "", "Wave"]
        return (
            buttons,
            [
                (label, str(round(v, 3)) if isinstance(v, float) else str(v))
                for label, v in (
                    ("Start", clip.start_marker),
                    ("End", clip.end_marker),
                    ("Loop start", clip.loop_start),
                    ("Loop end", clip.loop_end),
                    ("Gain", clip.gain_display_string),
                    ("Pitch", clip.pitch_coarse),
                    ("Cents", clip.pitch_fine),
                    ("Warp", clip.warp_mode),
                )
            ],
            clip.name,
        )

    def apply(self, pages, song, clip, param, auto, i, d, fine):
        if auto:
            if d:
                if i == 0:
                    self.pos = max(0, self.pos + d)
                if i == 1:
                    self.duration = max(1, self.duration + d)
                if i == 2:
                    self.a = clamp(self.a + d / 100, 0, 1)
                if i == 3:
                    self.b = clamp(self.b + d / 100, 0, 1)
                if i == 4:
                    self.count = clamp(self.count + d, 2, 128)
                return
            if i == 2:
                self.a, self.b = self.b, self.a
                return
            if i == 5:
                song.session_automation_record = not song.session_automation_record
                return
            if not param:
                return "Touch a device or mixer parameter"
            if i == 4:
                param.re_enable_automation()
                return
            if not clip or clip.is_arrangement_clip:
                return "Use Session or record a live pass"
            lo, hi = bounds(clip)
            if i == 3:
                if not fine:
                    return "SHIFT + D4 clears this parameter"
                clip.clear_envelope(param)
                return "Cleared " + param.name
            if i == 6:
                self.pos, self.duration = 0, max(1, round((hi - lo) * 4))
                return
            start = lo + self.pos / 4
            return automate(
                song,
                clip,
                param,
                start,
                min(self.duration / 4, hi - start),
                self.a,
                self.b,
                self.count if i == 0 else 1,
            )
        if not clip or clip.is_recording:
            return "Select a finished clip"
        if clip.is_midi_clip:
            selected = self.read(clip)
            if not d and i == 6 and (fine or self.markers):
                self.markers = not self.markers
                return
            if self.markers:
                if d and i < 4:
                    adjust_marker(clip, i, d, fine)
                return
            if d:
                if i == 0:
                    self.index = max(0, self.index + d)
                    return
                if i == 1:
                    self.lane = False
                    self.span = clamp(
                        min(self.span, len(self.all_notes) - self.index - 1) + d,
                        0,
                        max(0, len(self.all_notes) - self.index - 1),
                    )
                    return
                action = ("Velocity", "Length", "Chance", "Timing", "Ramp", "Transpose")[i - 2]
                if i == 7 and fine:
                    action = "Scale"
            else:
                if i == 0:
                    return pages.quantize_event_clip(clip)[1]
                if i == 4:
                    self.lane = not self.lane
                    return
                if i == 5:
                    self.index, self.span, self.lane = 0, 65535, False
                    return
                if i == 6:
                    clip.looping = not clip.looping
                    return
                action = ("", "Humanize", "Ratchet", "Mute")[i]
            if not selected:
                return "No notes"
            return edit_notes(song, clip, clip.get_notes_by_id(tuple(n.note_id for n in selected)), action, d)
        if not d:
            if i == 0:
                clip.looping = not clip.looping
            if i == 1:
                clip.warping = not clip.warping
            if i == 2:
                clip.muted = not clip.muted
            if i in (3, 4):
                import Live

                convert = (
                    Live.Conversions.create_midi_track_with_simpler
                    if i == 3
                    else Live.Conversions.create_drum_rack_from_audio_clip
                )
                convert(song, clip)
            return
        if i < 4:
            adjust_marker(clip, i, d, fine)
        elif i == 4:
            clip.gain = clamp(clip.gain + d / 500, 0, 1)
        elif i == 5:
            clip.pitch_coarse = clamp(clip.pitch_coarse + d, -48, 48)
        elif i == 6:
            clip.pitch_fine = clamp(clip.pitch_fine + d, -50, 50)
        elif i == 7:
            modes = list(clip.available_warp_modes)
            if modes:
                clip.warp_mode = modes[(modes.index(clip.warp_mode) + d) % len(modes)]
