"""Loop building on the Arrangement timeline, used while Live shows Arrangement View.

The loop brace is the "pattern": PATTERN + D1–D4 sizes it, tapping PATTERN creates a clip,
REC records into it with MIDI Arrangement Overdub so each pass layers, RESTART jumps to its start.
EVENTS and DUPLICATE act on the clip in Detail View, else the clip under the playhead on the track the
pads play.
"""
import math
from .looping import bar_length, clip_name

LIVE_ERRORS = (AttributeError, IndexError, RuntimeError, TypeError, ValueError)


def bar_of(song, beats):
    return int(float(beats) // bar_length(song)) + 1


def _span_range(song, start, length):
    first = bar_of(song, start)
    last = bar_of(song, float(start) + max(0.0, float(length)) - 0.001)
    return "bar %d" % first if first == last else "bars %d–%d" % (first, last)


def span(song):
    """'bars 9–12' for the loop brace."""
    return _span_range(song, song.loop_start, song.loop_length)


def set_brace(song, bars, start=None):
    """Turn the loop on with `bars` bars, starting at `start` or the bar the playhead is in when the loop is off."""
    bar = bar_length(song)
    if start is None:
        if song.loop:
            start = float(song.loop_start)
        else:
            start = (float(song.current_song_time) // bar) * bar
    song.loop_start = max(0.0, start)
    song.loop_length = bars * bar
    song.loop = True


def length(song, bars):
    """PATTERN + D1–D4 (or D5 for no loop)."""
    if bars:
        set_brace(song, bars)
        return True, "Loop %d bar%s · %s" % (bars, "" if bars == 1 else "s", span(song))
    song.loop = False
    return True, "Loop off · REC records until pressed again"


def next_section(song, bars):
    """Tap PATTERN: move the loop brace to the next section of the song, same length."""
    if not song.loop:
        set_brace(song, bars or 2)
        return True, "Loop " + span(song)
    song.loop_start = float(song.loop_start) + float(song.loop_length)
    if not song.is_playing:
        song.current_song_time = float(song.loop_start)
    return True, "Next section · " + span(song)


def _undo_step(song):
    begin_undo = getattr(song, "begin_undo_step", None)
    end_undo = getattr(song, "end_undo_step", None)
    if callable(begin_undo) and callable(end_undo):
        begin_undo()
        return end_undo
    return None


def _start_time_for_take(song):
    if song.loop:
        start = float(song.loop_start)
        if getattr(song, "punch_in", False):
            return max(0.0, start - bar_length(song))
        return start
    return float(song.current_song_time)


def record(song, bars, overdub):
    """REC in Arrangement: record with the existing loop brace (or linearly if loop is off), layering if overdub is on."""
    _ = bars
    if song.record_mode and song.is_playing:
        song.record_mode = False
        return True, "Recording off · still playing"
    if hasattr(song, "arrangement_overdub"):
        song.arrangement_overdub = bool(overdub)
    if not song.is_playing:
        song.current_song_time = _start_time_for_take(song)
    song.record_mode = True
    if not song.is_playing:
        song.start_playing()
    where = span(song) if song.loop else "bar %d" % bar_of(song, song.current_song_time)
    punch = " · punch" if song.loop and getattr(song, "punch_in", False) else ""
    return True, "Recording %s%s%s" % (where, " · layering" if overdub and song.loop else "", punch)


def retry_take(song, overdub):
    """Scrap the active take (stop + undo) and immediately restart recording from the take start."""
    if not (getattr(song, "record_mode", False) and getattr(song, "is_playing", False)):
        return False, "Not recording"
    song.stop_playing()
    if getattr(song, "can_undo", False) and callable(getattr(song, "undo", None)):
        song.undo()
    if hasattr(song, "arrangement_overdub"):
        song.arrangement_overdub = bool(overdub)
    song.current_song_time = _start_time_for_take(song)
    song.record_mode = True
    song.start_playing()
    where = span(song) if song.loop else "bar %d" % bar_of(song, song.current_song_time)
    return True, "Retrying take · " + where


def take(song):
    """Progress through the loop brace while Arrangement Record is actively recording."""
    if getattr(song, "is_counting_in", False):
        return dict(state="count-in", pos=float(song.current_song_time), length=0, bar=bar_length(song))
    if not song.record_mode or not song.is_playing:
        return None
    bar = bar_length(song)
    now = float(song.current_song_time)
    if song.loop and float(song.loop_length) > 0:
        size = float(song.loop_length)
        pos = (now - float(song.loop_start)) % size if now >= float(song.loop_start) else 0.0
    else:
        size, pos = 0.0, now
    state = "overdub" if getattr(song, "arrangement_overdub", False) else "recording"
    return dict(state=state, pos=round(pos, 2), length=round(size, 2), bar=bar)


def clip_at(song, track):
    """The clip on `track` under the playhead, or at the loop start."""
    if track is None:
        return None
    times = [float(song.current_song_time)]
    if song.loop:
        times.append(float(song.loop_start))
    try:
        clips = list(track.arrangement_clips)
    except LIVE_ERRORS:
        return None
    for t in times:
        for clip in clips:
            if float(clip.start_time) <= t < float(clip.end_time):
                return clip
    return None


def edit_clip(song, track):
    """EVENTS and DUPLICATE: the clip in Detail View if it belongs to the active track, else under the playhead."""
    selected = getattr(song.view, "selected_track", None)
    active = tuple(t for t in (track, selected) if t is not None)
    clip = getattr(song.view, "detail_clip", None)
    if clip is not None:
        try:
            _ = clip.name
            owner = getattr(clip, "canonical_parent", None)
            if owner is not None and not hasattr(owner, "arrangement_clips") and not hasattr(owner, "devices"):
                owner = getattr(owner, "canonical_parent", None)
            if owner is None or not active or owner in active:
                return clip
        except LIVE_ERRORS:
            pass
    return clip_at(song, track) or clip_at(song, selected)


EPSILON = 0.00001
SNAP = 0.001   # Beats. Wider than one audio sample at any tempo Live allows.


def selected_clip(song):
    """The clip explicitly selected in Detail View, if it is on the selected track's Arrangement."""
    track = song.view.selected_track
    clip = getattr(song.view, "detail_clip", None)
    if clip is not None and clip in getattr(track, "arrangement_clips", ()):
        return clip
    return None


def timeline_target(song):
    """The selected Arrangement clip, else the clip under the playhead on the selected track."""
    return selected_clip(song) or clip_at(song, song.view.selected_track)


def matches(clip, start, end):
    """True when `clip` is still the clip the host saw at [start, end) (positions rounded to 3 places)."""
    try:
        return abs(float(clip.start_time) - float(start)) < 0.001 and abs(float(clip.end_time) - float(end)) < 0.001
    except (TypeError, ValueError):
        return False


def overlaps(clip, start, end):
    return float(clip.start_time) < end - EPSILON and float(clip.end_time) > start + EPSILON


def target_label(song, clip):
    if clip is None:
        return "No clip selected"
    first = bar_of(song, clip.start_time)
    last = bar_of(song, max(clip.start_time, clip.end_time - EPSILON))
    bars = "bar %d" % first if last == first else "bars %d–%d" % (first, last)
    return "%s · %s" % (clip_name(clip), bars)


def move_clip(song, clip, bars):
    """Move by whole bars, including moves overlapping the source. Other clips stay intact."""
    track = song.view.selected_track
    clips = list(getattr(track, "arrangement_clips", ()) or ())
    if not bars or clip is None or clip not in clips:
        return False, "Select an Arrangement clip to move"
    if getattr(clip, "is_recording", False):
        return False, "Finish recording before moving the clip"
    start, end = float(clip.start_time), float(clip.end_time)
    dest = start + bars * bar_length(song)
    length = end - start
    if dest < -EPSILON:
        return False, "Move would cross bar 1"
    dest = max(0., dest)
    if any(c != clip and overlaps(c, dest, dest + length) for c in clips):
        return False, "Destination occupied"
    changed = False

    def copy(source, position):
        nonlocal changed
        made = track.duplicate_clip_to_arrangement(source, position)
        changed = True
        if made is not None:
            return made
        # Older Live versions return nothing: find the copy. Audio clips can snap to a sample boundary.
        return min((c for c in track.arrangement_clips if abs(c.start_time - position) < SNAP),
                   key=lambda c: abs(c.start_time - position))

    failed = False
    song.begin_undo_step()
    try:
        if dest < end and dest + length > start:
            # Stage clear of both ranges before removing the original.
            staging = copy(clip, max(max(c.end_time for c in clips), dest + length) + bar_length(song))
            track.delete_clip(clip)
            moved = copy(staging, dest)
            track.delete_clip(staging)
        else:
            moved = copy(clip, dest)
            track.delete_clip(clip)
    except (ValueError,) + LIVE_ERRORS:
        failed = True
    finally:
        song.end_undo_step()
    if failed:
        if changed:
            try:
                song.undo()
            except LIVE_ERRORS:
                return False, "Live couldn't move this clip · check the track and undo"
        return False, "Live couldn't move this clip"
    try:
        song.view.detail_clip = moved
    except LIVE_ERRORS:
        pass  # The move is done; only the Detail View focus failed.
    return True, "Moved " + target_label(song, moved)


def duplicate(song, clip):
    """Copy an Arrangement clip right after itself."""
    if clip is None or not getattr(clip, "is_arrangement_clip", False):
        return False, "Select a clip on the timeline to duplicate"
    track = getattr(clip, "canonical_parent", None)
    try:
        end = float(clip.end_time)
        track.duplicate_clip_to_arrangement(clip, end)
    except LIVE_ERRORS:
        return False, "Live can't copy " + clip_name(clip) + " here"
    return True, "Copied %s to bar %d" % (clip_name(clip), bar_of(song, end))


def to_bar_one(song, bars=2):
    """Snap the loop brace and playhead back to bar 1, keeping the current loop length."""
    bar = bar_length(song)
    cur_len = float(getattr(song, "loop_length", 0.0) or 0.0)
    if cur_len < bar:
        song.loop_length = (bars or 2) * bar
    song.loop_start = 0.0
    song.loop = True
    song.current_song_time = 0.0
    return True, "Loop at bar 1 · " + span(song)


def at_playhead(song, bars=2):
    """Move the loop brace start to the bar the playhead is currently in, keeping the current loop length."""
    bar = bar_length(song)
    start = max(0.0, (float(song.current_song_time) // bar) * bar)
    if float(getattr(song, "loop_length", 0.0) or 0.0) < bar:
        song.loop_length = (bars or 2) * bar
    song.loop_start = start
    song.loop = True
    return True, "Loop at playhead · " + span(song)


def toggle_loop(song):
    song.loop = not bool(song.loop)
    return True, ("Loop on · " + span(song)) if song.loop else "Loop off"


def shift_section(song, delta, bars=2):
    """Move the loop brace forward or backward by one full loop length."""
    if not song.loop:
        set_brace(song, bars or 2)
        return True, "Loop " + span(song)
    size = max(bar_length(song), float(song.loop_length))
    song.loop_start = max(0.0, float(song.loop_start) + delta * size)
    if not song.is_playing:
        song.current_song_time = float(song.loop_start)
    direction = "Next section" if delta > 0 else "Previous section"
    return True, direction + " · " + span(song)


def move_brace(song, delta, fine=False):
    """Slide the entire loop brace left or right by bars (or beats with fine)."""
    step = float(delta) * (1.0 if fine else bar_length(song))
    song.loop_start = max(0.0, float(song.loop_start) + step)
    song.loop = True
    if not song.is_playing:
        song.current_song_time = float(song.loop_start)
    return True, "Loop " + span(song)


def move_start(song, delta, fine=False):
    """Move only the left edge of the loop brace, keeping the right edge anchored."""
    unit = 1.0 if fine else bar_length(song)
    old_start = float(song.loop_start)
    old_end = old_start + max(unit, float(song.loop_length))
    new_start = max(0.0, min(old_end - unit, old_start + float(delta) * unit))
    song.loop_start = new_start
    song.loop_length = old_end - new_start
    song.loop = True
    if not song.is_playing:
        song.current_song_time = new_start
    return True, "Loop start · " + span(song)


def move_end(song, delta, fine=False):
    """Move only the right edge of the loop brace, keeping the left edge anchored."""
    unit = 1.0 if fine else bar_length(song)
    new_len = max(unit, float(song.loop_length) + float(delta) * unit)
    song.loop_length = new_len
    song.loop = True
    return True, "Loop end · " + span(song)


def scrub_playhead(song, delta, fine=False):
    """Move the timeline playhead by bars (or beats with fine)."""
    unit = 1.0 if fine else bar_length(song)
    song.current_song_time = max(0.0, float(song.current_song_time) + float(delta) * unit)
    return True, "Playhead · bar %d" % bar_of(song, song.current_song_time)


def _place(song, plan, start, length, label, *, advance=True):
    """Only place whole clips in free space. Group all writes into one Live undo step."""
    if not plan:
        return False, "No clips to place"
    if len(plan) > 512 or getattr(song, "record_mode", False):
        return False, "Stop recording or choose a smaller section"
    checked = []
    for track, clip, pos in plan:
        if getattr(track, "is_frozen", False) or getattr(clip, "is_recording", False):
            return False, "Frozen track or recording clip"
        if any(track is t for t in checked):
            continue
        checked.append(track)
        if any(overlaps(c, start, start + length) for c in getattr(track, "arrangement_clips", ())):
            return False, "Destination occupied · " + str(getattr(track, "name", "track"))[:24]
    finish = _undo_step(song)
    copied = 0
    try:
        for track, clip, pos in plan:
            track.duplicate_clip_to_arrangement(clip, pos)
            copied += 1
    except LIVE_ERRORS:
        return False, ("Partial copy · Undo (%d clips)" % copied if copied else "Live refused placement")
    finally:
        if finish:
            finish()
    song.loop_start = start + length if advance else start
    song.loop_length = length
    song.loop = True
    if not song.is_playing:
        song.current_song_time = song.loop_start
    return True, "%s %d clip%s · %s" % (label, copied, "" if copied == 1 else "s", _span_range(song, start, length))


def duplicate_section(song, *, at_playhead=False):
    if not song.loop or song.loop_length <= 0:
        return False, "Turn Loop on to duplicate a section"
    start, length = float(song.loop_start), float(song.loop_length)
    end = start + length
    if at_playhead and song.is_playing:
        return False, "Stop playback to place the section"
    dest = float(song.current_song_time) if at_playhead else end
    if dest < 0 or (dest < end and dest + length > start):
        return False, "Choose a destination outside the loop"
    plan = []
    for track in song.tracks:
        for clip in track.arrangement_clips:
            if overlaps(clip, dest, dest + length):
                return False, "Destination occupied or clip crosses section end"
            if overlaps(clip, start, end):
                if clip.start_time < start - EPSILON or clip.end_time > end + EPSILON:
                    return False, "Clip crosses section boundary"
                plan.append((track, clip, dest + (clip.start_time - start)))
    return _place(song, plan, dest, length, "Copied", advance=False)


def delete_clip(song, track, timeline=False):
    """Delete the active Arrangement clip (Detail View or under playhead)."""
    clip = timeline_target(song) if timeline else edit_clip(song, track)
    if clip is None or not getattr(clip, "is_arrangement_clip", False):
        return False, "Select or play over an Arrangement clip to delete"
    owner = getattr(clip, "canonical_parent", None)
    if owner is None or not hasattr(owner, "delete_clip"):
        return False, "Live can't delete " + clip_name(clip)
    title = clip_name(clip)
    begin_undo = getattr(song, "begin_undo_step", None)
    end_undo = getattr(song, "end_undo_step", None)
    undo_started = callable(begin_undo) and callable(end_undo)
    if undo_started:
        begin_undo()
    try:
        owner.delete_clip(clip)
    except LIVE_ERRORS:
        return False, "Live can't delete " + title
    finally:
        if undo_started:
            end_undo()
    return True, "Deleted " + title


def create_clip(song, track, bars=2):
    """Create an empty MIDI clip on `track` spanning the loop brace, or `bars` at the playhead."""
    if track is None or not getattr(track, "has_midi_input", False):
        return False, "Select a MIDI track"
    if getattr(track, "is_frozen", False):
        return False, "Unfreeze %s first" % str(getattr(track, "name", "") or "track")[:24]
    creator = getattr(track, "create_midi_clip", None)
    if not callable(creator):
        return False, "Live can't create an Arrangement clip here"
    bar = bar_length(song)
    if getattr(song, "loop", False) and float(getattr(song, "loop_length", 0.0) or 0.0) >= bar - EPSILON:
        start = max(0.0, float(song.loop_start))
        length = float(song.loop_length)
    else:
        start = max(0.0, (float(song.current_song_time) // bar) * bar)
        length = max(bar, (bars or 2) * bar)
    clips = list(getattr(track, "arrangement_clips", ()) or ())
    if any(overlaps(c, start, start + length) for c in clips):
        return False, "Clip already at " + _span_range(song, start, length)
    end_undo = _undo_step(song)
    created = None
    try:
        created = creator(start, length)
        if created is None:
            created = min(
                (c for c in getattr(track, "arrangement_clips", ()) or ()
                 if abs(float(getattr(c, "start_time", -999)) - start) < SNAP),
                key=lambda c: abs(float(c.start_time) - start),
                default=None,
            )
    except LIVE_ERRORS:
        return False, "Live couldn't create the clip"
    finally:
        if end_undo is not None:
            end_undo()
    if created is not None:
        try:
            song.view.detail_clip = created
        except LIVE_ERRORS:
            pass
    count = round(length / bar, 2)
    return True, "New %g-bar clip · %s" % (count, _span_range(song, start, length))


def fit_loop_to_clip(song, clip):
    """Snap the Arrangement loop brace tightly around `clip` and enable Loop."""
    if clip is None or not getattr(clip, "is_arrangement_clip", False):
        return False, "Select an Arrangement clip to loop"
    start = max(0.0, float(clip.start_time))
    length = max(bar_length(song), float(clip.end_time) - float(clip.start_time))
    song.loop_start = start
    song.loop_length = length
    song.loop = True
    return True, "Loop · " + target_label(song, clip)


def toggle_punch(song):
    """Toggle Punch-In and Punch-Out together in Arrangement View."""
    if not (hasattr(song, "punch_in") and hasattr(song, "punch_out")):
        return False, "Punch not available"
    if bool(song.punch_in) or bool(song.punch_out):
        song.punch_in = False
        song.punch_out = False
        return True, "Punch off"
    bar = bar_length(song)
    if float(getattr(song, "loop_length", 0.0) or 0.0) < bar:
        song.loop_length = 2 * bar
    song.loop = True
    song.punch_in = True
    song.punch_out = True
    return True, "Punch in/out · " + span(song)


def cue_points(song):
    """Sorted list of (time_beats, name) for Live's Arrangement locators."""
    items = []
    for cue in getattr(song, "cue_points", ()) or ():
        try:
            items.append((float(cue.time), str(getattr(cue, "name", "") or "")[:16]))
        except LIVE_ERRORS:
            continue
    items.sort(key=lambda pair: pair[0])
    return items


def set_cue(song):
    """Add or delete a locator at the current playhead / insert marker."""
    fn = getattr(song, "set_or_delete_cue", None)
    if not callable(fn):
        return False, "Locators unavailable"
    try:
        fn()
    except LIVE_ERRORS:
        return False, "Couldn't update locator"
    return True, "Locator at bar %d" % bar_of(song, song.current_song_time)


def jump_cue(song, delta):
    """Jump to the next (delta > 0) or previous (delta < 0) Arrangement locator."""
    cues = cue_points(song)
    if not cues:
        return False, "No locators · press Set Cue to add one"
    now = float(getattr(song, "current_song_time", 0.0) or 0.0)
    if delta > 0:
        fn = getattr(song, "jump_to_next_cue", None)
        if callable(fn):
            try:
                fn()
            except LIVE_ERRORS:
                pass
        else:
            later = [t for t, _ in cues if t > now + EPSILON]
            song.current_song_time = later[0] if later else cues[-1][0]
    elif delta < 0:
        fn = getattr(song, "jump_to_prev_cue", None)
        if callable(fn):
            try:
                fn()
            except LIVE_ERRORS:
                pass
        else:
            earlier = [t for t, _ in cues if t < now - EPSILON]
            song.current_song_time = earlier[-1] if earlier else cues[0][0]
    landed = float(getattr(song, "current_song_time", now) or 0.0)
    matched = next((name for t, name in cues if abs(t - landed) < SNAP and name), "")
    label = matched if matched else "Locator"
    return True, "%s · bar %d" % (label, bar_of(song, landed))


def stamp_scene(song, scene_index=None, bars=2, *, only_track=None, explicit_bars=None):
    """Place the requested row, or fall back to playing clips only for implicit selection."""
    scenes = list(song.scenes)
    selected = getattr(song.view, "selected_scene", None)
    idx = scene_index if scene_index is not None else (scenes.index(selected) if selected in scenes else None)
    tracks = [only_track] if only_track is not None else list(song.tracks)

    def sources(playing):
        for track in tracks:
            i = getattr(track, "playing_slot_index", -1) if playing else idx
            slots = getattr(track, "clip_slots", ())
            if i is not None and 0 <= i < len(slots) and slots[i].has_clip:
                yield track, slots[i].clip

    items = list(sources(False))
    if not items and scene_index is None:
        items = list(sources(True))
    if not items:
        return False, "No clips in scene to stamp"
    bar = bar_length(song)
    dest = float(song.loop_start) if song.loop else max(0., song.current_song_time // bar * bar)
    longest = max(float(c.length) for _, c in items)
    length = (explicit_bars * bar if explicit_bars else float(song.loop_length) if song.loop
              else max(bar, math.ceil(longest / bar) * bar))
    plan = []
    for track, clip in items:
        if getattr(clip, "is_audio_clip", False) and not getattr(clip, "warping", False):
            return False, "Warp audio before placing by bars"
        size = float(clip.length)
        if size <= 0 or size > length + EPSILON:
            return False, "Choose a longer section"
        repeats = 1
        if getattr(clip, "looping", False):
            repeats = round(length / size)
            if abs(repeats * size - length) > EPSILON:
                return False, "Loop does not fit section evenly"
        if repeats + len(plan) > 512:
            return False, "Choose a smaller section"
        plan.extend((track, clip, dest + n * size) for n in range(repeats))
    ok, message = _place(song, plan, dest, length, "Stamped", advance=only_track is None)
    if ok:
        target = song if only_track is None else only_track
        if getattr(target, "back_to_arranger", False):
            try:
                target.back_to_arranger = False
            except LIVE_ERRORS:
                message += " · Return to Arrangement in Live"
    return ok, message
