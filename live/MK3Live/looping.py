"""Maschine-style loop recording and clip edits. Runs on Live's control-surface thread.

REC records a fixed number of bars into the slot where the pads play. When the take ends Live keeps
looping it, and with overdub on (the default, like Maschine) Session Record turns on so later passes
layer on top. D1 in EVENTS quantizes with the chosen grid and strength.
"""
import time

LENGTHS = (1, 2, 4, 8)  # bars offered on PATTERN + D1–D4; 0 records until REC is pressed again.

# (label, Live.Song.RecordingQuantization member, fallback value). Live's own Move script passes these
# values to Clip.quantize.
GRIDS = (
    ("1/4", "rec_q_quarter", 1),
    ("1/8", "rec_q_eight", 2),
    ("1/16", "rec_q_sixtenth", 5),
    ("1/32", "rec_q_thirtysecond", 8),
)
TRIPLETS = {1: ("1/8T", "rec_q_eight_triplet", 3), 2: ("1/16T", "rec_q_sixtenth_triplet", 6)}
STRENGTHS = (0.5, 0.75, 1.0)


def _quantization(member, fallback):
    try:
        import Live
        return int(getattr(Live.Song.RecordingQuantization, member))
    except (ImportError, AttributeError, TypeError, ValueError):
        return fallback


def bar_length(song):
    return float(getattr(song, "signature_numerator", 4)) * 4.0 / float(getattr(song, "signature_denominator", 4))


def clip_name(clip):
    name = str(getattr(clip, "name", "") or "").strip()[:24]
    return name or ("MIDI Clip" if getattr(clip, "is_midi_clip", False) else "Audio Clip")


class Looper:
    def __init__(self):
        self.bars = 2
        self.overdub = True
        self.grid = 2
        self.triplet = False
        self.strength = 2
        self.pending = None  # (slot, deadline) of a fixed-length take that turns overdub on when it ends

    # Settings ---------------------------------------------------------------------------------

    def grid_entry(self):
        if self.triplet and self.grid in TRIPLETS:
            return TRIPLETS[self.grid]
        return GRIDS[self.grid]

    def grid_label(self):
        return self.grid_entry()[0]

    def grid_value(self):
        _, member, fallback = self.grid_entry()
        return _quantization(member, fallback)

    def state(self, song):
        record_q = int(getattr(song, "midi_recording_quantization", 0) or 0)
        bar = bar_length(song)
        loop_start = float(getattr(song, "loop_start", 0.0) or 0.0)
        loop_length = float(getattr(song, "loop_length", 0.0) or 0.0)
        clock = self.playhead_clock(song, loop_start=loop_start, loop_length=loop_length)
        playhead = clock["playheadBeat"] if "playheadBeat" in clock else float(getattr(song, "current_song_time", 0.0) or 0.0)
        return dict(bars=self.bars, overdub=self.overdub, grid=self.grid, triplet=self.triplet,
                    strength=int(STRENGTHS[self.strength] * 100), gridLabel=self.grid_label(),
                    recordQuantize=record_q != 0,
                    loopStart=round(loop_start, 2), loopLength=round(loop_length, 2), bar=bar,
                    playhead=round(playhead, 2),
                    **clock,
                    punchIn=bool(getattr(song, "punch_in", False)),
                    punchOut=bool(getattr(song, "punch_out", False)))

    def playhead_clock(self, song, *, loop_start=None, loop_length=None):
        """The song position with its read time, so the PATTERN view can move its playhead between snapshots."""
        from .clip_view import PlayheadAnchor
        if getattr(self, "anchor", None) is None:
            self.anchor = PlayheadAnchor()
        try:
            beat = float(getattr(song, "current_song_time", 0.0) or 0.0)
            loop_on = bool(getattr(song, "loop", False))
            if loop_start is None:
                loop_start = float(getattr(song, "loop_start", 0.0) or 0.0)
            if loop_length is None:
                loop_length = float(getattr(song, "loop_length", 0.0) or 0.0)
            wrap = loop_length if loop_on and loop_length > 0 else None
            data = self.anchor.read((loop_on, loop_start, loop_length), beat, bool(song.is_playing), float(song.tempo), wrap=wrap)
        except (AttributeError, RuntimeError, TypeError, ValueError):
            return {}
        return dict(playheadBeat=data["beat"], playheadNs=data["anchorNs"], playing=data["playing"], tempo=data["tempo"])

    def apply_setting(self, cmd, song):
        """PATTERN and EVENTS menus. Returns (ok, message)."""
        action = cmd.get("action")
        if action == "loop.length":
            bars = cmd.get("bars")
            if bars not in LENGTHS + (0,):
                return False, None
            self.bars = bars
            return True, ("Records %d bar%s" % (bars, "" if bars == 1 else "s")) if bars else "Records until you press REC"
        if action == "loop.overdub":
            self.overdub = not self.overdub
            return True, "After a take: keep overdubbing" if self.overdub else "After a take: just play"
        if action == "clip.grid":
            index = cmd.get("index")
            if type(index) is not int or not 0 <= index < len(GRIDS):
                return False, None
            self.grid = index
            if self.triplet and index not in TRIPLETS:
                self.triplet = False
            return True, "Quantize grid " + self.grid_label()
        if action == "clip.triplet":
            if self.grid not in TRIPLETS:
                return False, "Triplets work with 1/8 and 1/16"
            self.triplet = not self.triplet
            return True, "Quantize grid " + self.grid_label()
        if action == "clip.strength":
            self.strength = (self.strength + 1) % len(STRENGTHS)
            return True, "Quantize strength %d%%" % int(STRENGTHS[self.strength] * 100)
        if action == "clip.record_quantize":
            if not hasattr(song, "midi_recording_quantization"):
                return False, None
            on = int(song.midi_recording_quantization or 0) != 0
            song.midi_recording_quantization = 0 if on else self.grid_value()
            return True, "Record quantize off" if on else "Record quantize " + self.grid_label()
        return False, None

    # Recording --------------------------------------------------------------------------------

    def record(self, song, slot, track):
        """REC on the slot where the pads play. Returns (ok, message)."""
        if slot.is_triggered:
            return True, "Waiting for launch"
        clip = slot.clip if slot.has_clip else None
        if clip is not None and getattr(clip, "is_overdubbing", False):
            song.session_record = False
            self.pending = None
            return True, "Overdub off"
        if clip is not None and clip.is_recording:
            self.pending = None
            slot.fire()
            return True, "Take finished · looping"
        if clip is None:
            name = str(getattr(track, "name", "") or "")[:24]
            if self.bars:
                beats = self.bars * bar_length(song)
                try:
                    slot.fire(record_length=beats)
                except TypeError:
                    trigger = getattr(song, "trigger_session_record", None)
                    if callable(trigger):
                        try:
                            trigger(beats)
                        except TypeError:
                            slot.fire()
                            return True, "Recording into " + name
                    else:
                        # A Live build without fixed-length recording records until REC is pressed again.
                        slot.fire()
                        return True, "Recording into " + name
                self.pending = (slot, time.monotonic() + 60 + beats * 60.0 / max(20.0, float(song.tempo))) if self.overdub else None
                return True, "Recording %d bar%s into %s" % (self.bars, "" if self.bars == 1 else "s", name)
            slot.fire()
            return True, "Recording into " + name
        if hasattr(song, "session_record"):
            song.session_record = not bool(song.session_record)
            return True, "Overdub on" if song.session_record else "Overdub off"
        return False, None

    def tick(self, song):
        """After a fixed-length take ends and loops, turn Session Record on to keep overdubbing."""
        if self.pending is None:
            return False
        slot, deadline = self.pending
        try:
            if time.monotonic() > deadline or not song.is_playing:
                self.pending = None
                return False
            if slot.has_clip and not slot.clip.is_recording and slot.clip.is_playing:
                self.pending = None
                if not song.session_record:
                    song.session_record = True
                    return True
        except (AttributeError, RuntimeError, TypeError, ValueError):
            self.pending = None
        return False

    def take(self, slot, bar_len=4.0):
        """Progress of the take or overdub in `slot`, for the screens and the REC light."""
        clip = slot.clip if slot is not None and slot.has_clip else None
        if slot is not None and slot.is_triggered and clip is None:
            return dict(state="waiting", pos=0.0, length=0.0, bar=bar_len)
        if clip is None:
            return None
        overdub = bool(getattr(clip, "is_overdubbing", False))
        if not (clip.is_recording or overdub):
            return None
        start = float(getattr(clip, "loop_start", 0.0) or 0.0)
        pos = max(0.0, float(getattr(clip, "playing_position", 0.0) or 0.0) - start)
        if overdub:
            length = float(getattr(clip, "loop_end", 0.0) or 0.0) - start
        else:
            length = self.bars * bar_len
        return dict(state="overdub" if overdub else "recording", pos=round(pos, 2), length=round(max(0.0, length), 2),
                    bar=bar_len)

    # Clip edits -------------------------------------------------------------------------------

    def quantize(self, clip, amount=None):
        if clip is None or not getattr(clip, "is_midi_clip", False):
            return False, "Select a MIDI clip to quantize"
        strength = STRENGTHS[self.strength] if amount is None else max(0.0, min(1.0, float(amount)))
        clip.quantize(self.grid_value(), strength)
        return True, "Quantized %s · %s · %d%%" % (clip_name(clip), self.grid_label(), int(strength * 100))
