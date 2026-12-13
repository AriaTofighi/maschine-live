"""Shared edit target and MIDI clipboard for the printed SHIFT shortcuts."""
from . import arrangement
from .looping import clip_name
from .notes import NOTE_NAMES, make_note
from .interop import LIVE_ERRORS, same, undo_step


def studio_target(song, arranger):
    if arranger:
        return arrangement.timeline_target(song)
    slot = song.view.highlighted_clip_slot
    return (
        slot.clip
        if slot and slot.has_clip and slot in getattr(song.view.selected_track, "clip_slots", ())
        else None
    )


def scene_slot(song, track):
    try:
        selected = getattr(song.view, "selected_scene", None)
        if selected is None:
            return None
        slots = getattr(track, "clip_slots", ())
        for index, scene in enumerate(getattr(song, "scenes", ())):
            if same(scene, selected):
                return slots[index] if index < len(slots) else None
    except LIVE_ERRORS:
        pass
    return None


def resolve_edit_clip(song, arranger, route_track, mode=None, *, allow_detail=True):
    if arranger:
        if mode == "Arrange":
            return None, arrangement.timeline_target(song)
        return None, arrangement.edit_clip(song, route_track)
    slot = getattr(song.view, "highlighted_clip_slot", None)
    if getattr(slot, "has_clip", False):
        return slot, slot.clip
    target = scene_slot(song, route_track)
    if getattr(target, "has_clip", False):
        return target, target.clip
    if not allow_detail:
        return None, None
    if slot is None:
        slot = target
    detail = getattr(song.view, "detail_clip", None)
    if detail is not None and getattr(detail, "is_arrangement_clip", None) is False:
        parent = getattr(detail, "canonical_parent", None)
        return (parent if getattr(parent, "has_clip", False) else None), detail
    return slot, None


def bounds(clip):
    if getattr(clip, "looping", False):
        return float(clip.loop_start), float(clip.loop_end)
    return 0.0, float(clip.length)


def note_span(clip):
    return max(0.0, float(clip.length), float(getattr(clip, "loop_end", 0)))


def target_notes(clip, pages, drums, nudge=False, window=None):
    if pages.mode == "Step" and pages.steps.clip == clip and pages.steps.note_id is not None:
        notes = clip.get_notes_by_id((pages.steps.note_id,))
        if window is not None and len(notes) and not window[0] <= notes[0].start_time < window[1]:
            return (), "step"
        return notes, "step"
    start, end = window if window is not None else (0., note_span(clip))
    span = end - start
    if span <= 0:
        return (), "clip"
    if nudge and pages.mode == "Drum" and drums.binding:
        rack = drums.binding[1]
        pad = getattr(getattr(rack, "view", None), "selected_drum_pad", None)
        if pad is not None:
            notes = clip.get_notes_extended(pad.note, 1, start, span)
            if len(notes):
                return notes, str(pad.name)
    return clip.get_notes_extended(0, 128, start, span), "clip"


class ClipOps:
    actions = ("clip.nudge", "clip.clear", "clip.clear_auto", "clip.copy", "clip.paste", "clip.transpose")

    def __init__(self, factory=make_note):
        self.factory = factory
        self.clipboard = None

    def apply(self, cmd, song, pages, drums, looper):
        action = cmd["action"]
        _, clip = resolve_edit_clip(song, pages.arranger, pages.route_track, mode=pages.mode)
        if action == "clip.paste":
            return self.paste(song, pages, clip)
        if action == "clip.clear_auto":
            if clip is None:
                return False, "Select a clip to clear automation"
            with undo_step(song):
                clip.clear_all_envelopes()
            return True, "Cleared automation · " + clip_name(clip)
        delta = cmd.get("semitones")
        if action == "clip.transpose" and (type(delta) is not int or delta not in (-12, -1, 1, 12)):
            return False, "Invalid pitch interval"
        if not getattr(clip, "is_midi_clip", False):
            if action == "clip.transpose" and pages.pad_mode in ("Keys", "Chords"):
                keys = pages.keys if pages.pad_mode == "Keys" else pages.chords
                if abs(delta) == 1:
                    return True, "Root " + NOTE_NAMES[pages.key.step_root(song, delta)]
                low, high = (0, 10) if keys is pages.keys else (1, 7)
                keys.octave = max(low, min(high, keys.octave + delta // 12))
                return True, "Octave %d" % (keys.octave - 2)
            return False, "Select a MIDI clip"
        if action == "clip.clear":
            pitch, count = (pages.steps.pitch, 1) if pages.mode == "Step" else (0, 128)
            span = note_span(clip)
            with undo_step(song):
                if hasattr(clip, "remove_notes_extended"):
                    clip.remove_notes_extended(pitch, count, 0., span)
                else:
                    notes = clip.get_notes_extended(pitch, count, 0., span)
                    clip.remove_notes_by_id(tuple(n.note_id for n in notes))
            return True, "Cleared " + clip_name(clip)
        start, end = bounds(clip)
        window = (start, end) if action in ("clip.nudge", "clip.copy") else None
        notes, scope = target_notes(clip, pages, drums, nudge=action == "clip.nudge", window=window)
        if action == "clip.copy":
            if scope == "step" and not len(notes):
                return False, "Select a step"
            base = notes[0].start_time if scope == "step" else start
            copied = [dict(pitch=n.pitch, start_time=n.start_time-base, duration=n.duration,
                           velocity=n.velocity, probability=n.probability, mute=n.mute) for n in notes]
            source = clip if scope != "step" and getattr(clip, "is_arrangement_clip", False) else None
            self.clipboard = copied, end - start, source
            return True, "Copied %d notes · %s" % (len(notes), clip_name(clip))
        if not len(notes):
            return False, "No notes to edit"
        if action == "clip.nudge":
            direction = cmd.get("delta")
            if type(direction) is not int or direction not in (-1, 1):
                return False, "Invalid nudge"
            grid = (1., .5, .25, .125)[looper.grid]
            if looper.triplet and looper.grid in (1, 2):
                grid *= 2/3
            amount = direction * max(1/64, grid/4)
            for note in notes:
                shifted = start + (note.start_time - start + amount) % (end - start)
                note.start_time = shifted if shifted < end else start
            message = "Nudged %s %s1/%d" % (scope, "+" if direction > 0 else "−", round(4/abs(amount)))
        else:
            if any(not 0 <= n.pitch + delta <= 127 for n in notes):
                return False, "At pitch limit"
            for note in notes:
                note.pitch += delta
            message = "Transposed %+d oct" % (delta // 12) if abs(delta) == 12 else "Transposed %+d st" % delta
        with undo_step(song):
            clip.apply_note_modifications(notes)
        if scope == "step":
            # The next Step snapshot resolves selection using the current pitch and 16-step page.
            # Follow the edited note so repeated transposes or wrapped nudges keep their target.
            note = notes[0]
            pages.steps.pitch = note.pitch
            page_width = 16 * pages.steps.durations[pages.steps.grid]
            pages.steps.page = max(0, int((note.start_time - start) // page_width))
        return True, message

    def paste(self, song, pages, clip):
        if self.clipboard is None:
            return False, "Nothing copied yet"
        notes, length, source = self.clipboard
        slot = getattr(song.view, "highlighted_clip_slot", None)
        track = song.view.selected_track
        create = not pages.arranger and slot is not None and not slot.has_clip
        if create:
            owner = getattr(slot, "canonical_parent", track)
            if (getattr(owner, "is_frozen", False) or not getattr(owner, "has_midi_input", False)
                    or slot not in getattr(owner, "clip_slots", ())):
                return False, "Select an empty MIDI slot"
        elif clip is None and pages.arranger and source is not None:
            target = track if pages.mode == "Arrange" else (pages.route_track or track)
            if not getattr(target, "has_midi_input", False) or getattr(target, "is_frozen", False):
                return False, "Select a MIDI track"
            with undo_step(song):
                target.duplicate_clip_to_arrangement(source, float(song.current_song_time))
            return True, "Pasted clip at bar %d" % arrangement.bar_of(song, song.current_song_time)
        elif not getattr(clip, "is_midi_clip", False):
            return False, "Select a MIDI clip to paste"
        offset = 0 if create else bounds(clip)[0]
        specs = tuple(self.factory(**dict(n, start_time=max(0., offset+n["start_time"]))) for n in notes)
        with undo_step(song):
            if create:
                slot.create_clip(max(1/64, length))
                clip = slot.clip
            if specs:
                clip.add_new_notes(specs)
        return True, "Pasted %d notes" % len(notes)
