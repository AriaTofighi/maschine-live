"""Loop building on the Arrangement timeline, used while Live shows Arrangement View.

The loop brace is the "pattern": PATTERN + D1–D4 sizes it, tapping PATTERN moves it to the next section,
REC records into it with MIDI Arrangement Overdub so each pass layers, RESTART jumps to its start.
EVENTS and DUPLICATE act on the clip in Detail View, else the clip under the playhead on the track the
pads play.
"""
from .looping import bar_length, clip_name

LIVE_ERRORS = (AttributeError, IndexError, RuntimeError, TypeError, ValueError)


def bar_of(song, beats):
    return int(float(beats) // bar_length(song)) + 1


def span(song):
    """'bars 9–12' for the loop brace."""
    first = bar_of(song, song.loop_start)
    last = bar_of(song, float(song.loop_start) + float(song.loop_length) - 0.001)
    return "bar %d" % first if first == last else "bars %d–%d" % (first, last)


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


def record(song, bars, overdub):
    """REC in Arrangement: arm the loop brace, layer passes with MIDI overdub, record."""
    if song.record_mode:
        song.record_mode = False
        return True, "Recording off · still playing"
    if bars:
        set_brace(song, bars)
    if hasattr(song, "arrangement_overdub"):
        song.arrangement_overdub = bool(overdub)
    if not song.is_playing:
        song.current_song_time = float(song.loop_start) if song.loop else float(song.current_song_time)
    song.record_mode = True
    if not song.is_playing:
        song.start_playing()
    where = span(song) if song.loop else "bar %d" % bar_of(song, song.current_song_time)
    return True, "Recording %s%s" % (where, " · layering" if overdub and song.loop else "")


def take(song):
    """Progress through the loop brace while Arrangement Record is on."""
    if not song.record_mode:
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
    """EVENTS and DUPLICATE: the clip in Detail View, else the one under the playhead where the pads play."""
    clip = getattr(song.view, "detail_clip", None)
    if clip is not None:
        try:
            _ = clip.name
            return clip
        except LIVE_ERRORS:
            pass
    return clip_at(song, track) or clip_at(song, song.view.selected_track)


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
