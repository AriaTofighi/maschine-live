"""Compact note snapshots and monotonic playhead anchors."""
from itertools import islice
import time

from . import arrangement
from .interop import LIVE_ERRORS
from .clip_ops import studio_target, scene_slot, bounds, resolve_edit_clip
from .drums import visible_rack
from .looping import bar_length, clip_name


PLAYHEAD_REFRESH_INTERVAL = 0.25


class PlayheadAnchor:
    def __init__(self):
        self.key = self.data = None
        self.next_refresh = 0.

    def read(self, key, beat, playing, tempo, wrap=None):
        now = time.monotonic_ns()
        signature = (key, playing, tempo, None if playing else beat)
        try:
            unchanged = signature == self.key
        except (RuntimeError, TypeError, ValueError):
            unchanged = False  # Live can invalidate a clip handle between snapshots.
        if unchanged and playing and now < self.next_refresh and self.data is not None:
            predicted = self.data["beat"] + max(0.0, (now - self.data["anchorNs"]) / 1e9) * tempo / 60.0
            error = beat - predicted
            if wrap and wrap > 0:
                error = (error + wrap * 0.5) % wrap - wrap * 0.5
            if abs(error) < 0.25:
                return self.data
        if not unchanged or playing:
            self.key = signature
            self.data = dict(beat=beat, playing=playing, tempo=tempo, anchorNs=now)
            self.next_refresh = now + int(PLAYHEAD_REFRESH_INTERVAL * 1e9)
        return self.data


def can_show_clip_view(pages):
    return (pages.mode == "Channel" and getattr(getattr(pages,"studio",None),"kind","")=="Events"
            or pages.mode in ("Drum", "Keys", "Chords")
            or pages.mode == "Arrange" and not pages.arrange.wide)


def is_armed(track):
    return bool(getattr(track, "can_be_armed", True) and not getattr(track, "is_frozen", False)
                and (getattr(track, "arm", False) or getattr(track, "implicit_arm", False)))


def recording_flags(clip):
    return bool(getattr(clip, "is_recording", False)), bool(getattr(clip, "is_overdubbing", False))


def performance_slot(song, track):
    """The track's currently playing Session slot, including takes outside the selected scene."""
    index = getattr(track, "playing_slot_index", -1)
    slots = getattr(track, "clip_slots", ())
    if 0 <= index < len(slots):
        return slots[index]
    return scene_slot(song, track)


def clip_view_target(song, pages):
    """Prefer the current performance take, then use the same context as the clip shortcuts."""
    if pages.mode == "Channel":
        return None, studio_target(song, pages.arranger), song.view.selected_track
    track = pages.route_track or song.view.selected_track
    if getattr(track, "has_midi_input", False) and song.is_playing:
        if pages.arranger:
            if getattr(song, "record_mode", False) and is_armed(track):
                clip = arrangement.clip_at(song, track)
                if any(recording_flags(clip)):
                    return None, clip, track
        else:
            slot = performance_slot(song, track)
            if getattr(slot, "has_clip", False) and any(recording_flags(slot.clip)):
                return slot, slot.clip, track

    slot, clip = resolve_edit_clip(song, pages.arranger, pages.route_track, mode=pages.mode)
    if clip is not None:
        parent = getattr(clip, "canonical_parent", None)
        if getattr(clip, "is_arrangement_clip", pages.arranger):
            track = parent or track
        else:
            slot = parent or slot
            track = getattr(slot, "canonical_parent", track)
    return slot, clip, track


def pitch_range(pitches, pages, song):
    if not pitches:
        if pages.pad_mode == "Chords":
            chords = pages.chords.compute(song)[3]
            pitches = [pitch for chord in chords for pitch in chord]
        else:
            pitches = [pitch for pitch in pages.keys.compute(song)[2] if pitch >= 0]
    low = max(0, min(pitches, default=48) - 2)
    high = min(127, max(pitches, default=72) + 2)
    low = max(0, min(low - max(0, 14-(high-low))//2, 113))
    return low, min(127, max(high, low+14))


def drum_lanes(rack, pitches):
    pads = {pad.note: pad for pad in getattr(rack, "drum_pads", rack.visible_drum_pads)}
    selected = getattr(rack.view, "selected_drum_pad", None)
    priority = ([selected.note] if selected is not None else []) + sorted(pitches)
    priority.extend(pitch for pitch, pad in pads.items() if pad.chains)
    lanes = []
    for pitch in sorted(list(dict.fromkeys(priority))[:16]):
        pad = pads.get(pitch)
        chains = getattr(pad, "chains", ())
        lanes.append(dict(pitch=pitch, name=str(getattr(pad, "name", pitch))[:12],
                          color=int(getattr(chains[0], "color", 0) or 0) if chains else 0))
    return lanes


def arrangement_preview_bounds(clip, is_audio):
    """Displayed clip-time interval and the timeline start's offset within it, in beats."""
    if is_audio and not getattr(clip, "warping", False):
        # Unwarped audio uses seconds internally. Its Arrangement span is in beats.
        return 0., float(clip.end_time) - float(clip.start_time), 0.
    start, end = bounds(clip)
    marker = float(getattr(clip, "start_marker", start))
    if getattr(clip, "looping", False):
        return start, end, marker - start
    # A trimmed clip's notes are still in absolute clip time.
    return marker, marker + (end - start), 0.


class ClipViewReader:
    def __init__(self):
        self.anchor = PlayheadAnchor()
        self.note_cache = None
        self.slot = self.clip = None

    def snapshot(self, song, pages, *, bars=None, reuse_notes=False):
        self.slot = self.clip = None
        if not can_show_clip_view(pages):
            return None
        slot, clip, track = clip_view_target(song, pages)
        self.slot = slot
        bar = bar_length(song)
        size = (bars or pages.looper.bars or 2) * bar
        start, end, beat, notes = 0., size, 0., []
        playing = bool(song.is_playing)
        recording = overdub = False
        arrangement_offset = None
        looping = True
        is_audio = False
        origin = 0.
        if clip is None:
            if not getattr(track, "has_midi_input", False) or not is_armed(track):
                return None
            if pages.arranger:
                if getattr(song, "loop", False):
                    origin = float(song.loop_start)
                    end = max(bar, float(song.loop_length))
                recording = playing and bool(getattr(song, "record_mode", False))
            else:
                recording = playing and bool(getattr(slot, "is_recording", False))
            if playing:
                beat = max(0., float(getattr(song, "current_song_time", 0.)) - origin)
        else:
            self.clip = clip
            is_audio = not getattr(clip, "is_midi_clip", False)
            recording, overdub = recording_flags(clip) if playing else (False, False)
            follow_arrangement = (pages.mode == "Arrange" and pages.arranger
                                  and getattr(clip, "is_arrangement_clip", True)
                                  and not (recording or overdub or getattr(track, "back_to_arranger", False)))
            looping = bool(getattr(clip, "looping", False))
            if follow_arrangement:
                start, end, arrangement_offset = arrangement_preview_bounds(clip, is_audio)
            else:
                start, end = bounds(clip)
            if is_audio and end <= start and hasattr(clip, "start_time") and hasattr(clip, "end_time"):
                start, end = 0., max(0., float(clip.end_time) - float(clip.start_time))
            if recording and not looping:
                # A new take can have zero length, then grow with every recorded event.
                end = max(end, start+size)
            if end <= start:
                return None
            if follow_arrangement:
                position = float(song.current_song_time)
                playing = playing and clip.start_time <= position < clip.end_time
                if playing:
                    beat = max(0., position - clip.start_time + arrangement_offset)
                    if not looping:
                        beat = min(beat, end - start)
            else:
                playing = playing and bool(getattr(clip, "is_playing", False) or recording or overdub)
                if playing:
                    beat = max(0., float(getattr(clip, "playing_position", start) or start) - start)

        span = end - start
        loop_key = (clip if clip is not None else track, start, end, origin, pages.arranger, arrangement_offset, looping)
        clock = self.anchor.read(loop_key, beat % span if looping else beat, playing, float(song.tempo),
                                 wrap=span if looping else None)
        if arrangement_offset is not None:
            # The host uses this offset with the left panel's song clock between snapshots.
            clock = dict(clock, arrangementOffset=arrangement_offset)
        if is_audio:
            return dict(clock, name=clip_name(clip),
                        color=int(getattr(clip, "color", 0) or 0),
                        isAudio=True, isDrum=False, loopStart=start, loopEnd=end, bar=bar,
                        recording=recording, overdub=False, minPitch=0, maxPitch=127, lanes=[], notes=[],
                        filePath=str(getattr(clip, "file_path", "") or "")[:2048],
                        gainText=str(getattr(clip, "gain_display_string", "") or "")[:16],
                        pitchCoarse=int(getattr(clip, "pitch_coarse", 0) or 0),
                        warping=bool(getattr(clip, "warping", False)),
                        looping=looping,
                        muted=bool(getattr(clip, "muted", False)))
        if clip is not None:
            key = (clip, start, end)
            try:
                cached = reuse_notes and not (recording or overdub) and self.note_cache and self.note_cache[0] == key
            except LIVE_ERRORS:
                cached = False
            if cached:
                notes = self.note_cache[1]
            else:
                raw = clip.get_notes_extended(0, 128, start, end-start)
                notes = [[int(n.pitch), round(float(n.start_time)-start, 3), round(float(n.duration), 3),
                          int(n.velocity), int(n.mute)] for n in islice(raw, 256)]
                self.note_cache = None if recording or overdub else (key, notes)

        rack = visible_rack(getattr(track, "devices", ()))
        pitches = {note[0] for note in notes}
        if rack is not None:
            low, high, lanes = 0, 127, drum_lanes(rack, pitches)
        else:
            low, high = pitch_range(pitches, pages, song)
            lanes = []
        return dict(clock,
                    name=clip_name(clip) if clip is not None else "Ready to record",
                    color=int(getattr(clip if clip is not None else track, "color", 0) or 0),
                    isAudio=False, isDrum=rack is not None, loopStart=start, loopEnd=end, bar=bar, recording=recording,
                    overdub=overdub, looping=looping,
                    minPitch=low, maxPitch=high, lanes=lanes, notes=notes)
