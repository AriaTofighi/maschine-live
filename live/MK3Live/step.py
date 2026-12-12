"""Read one MIDI lane and edit only explicit Live note IDs."""
from contextlib import contextmanager
import math
import time

NOTE_NAMES = ("C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B")


@contextmanager
def undo_step(song):
    song.begin_undo_step()
    try:
        yield
    finally:
        song.end_undo_step()


def make_note(**fields):
    import Live
    return Live.Clip.MidiNoteSpecification(**fields)


class Steps:
    durations = (0.5, 0.25, 0.125, 1/6)
    grids = ("1/8", "1/16", "1/32", "1/16T")

    def __init__(self, factory=make_note):
        self.factory = factory
        self.pitch = 36
        self.grid = 1
        self.page = 0
        self.note_id = None
        self.clip = None
        self.lock_value = .5
        self.anchor = None
        self.next_anchor = 0

    def read(self, pages, song):
        arranger = bool(getattr(pages, "arranger", False))
        slot = song.view.highlighted_clip_slot
        track = song.view.selected_track
        if arranger:
            from . import arrangement
            eligible = (getattr(track, "has_midi_input", False) and not track.is_frozen
                        and hasattr(track, "create_midi_clip"))
            clip = arrangement.edit_clip(song, getattr(pages, "route_track", None))
            if clip is not None and not getattr(clip, "is_midi_clip", False):
                clip = None
        else:
            eligible = track.has_midi_input and not track.is_frozen and slot in track.clip_slots
            clip = slot.clip if eligible and slot and slot.has_clip else None
            if clip and not (clip.is_midi_clip and clip.looping):
                clip = None
        try:
            same_clip = clip == self.clip
        except (RuntimeError, TypeError):
            same_clip = False
        if not same_clip:
            self.clip = clip
            self.page = 0
            self.note_id = None
            self.next_anchor = 0
        width = self.durations[self.grid]
        cells = [[] for _ in range(16)]
        start = end = 0
        clip_start = clip_end = 0.0
        if clip:
            looping = bool(getattr(clip, "looping", True))
            clip_start = float(getattr(clip, "loop_start", 0.0) or 0.0) if looping else 0.0
            clip_end = float(getattr(clip, "loop_end", 0.0) or 0.0) if looping else float(getattr(clip, "length", 0.0) or 0.0)
            span = max(width, clip_end - clip_start)
            self.page = max(0, min(self.page, math.ceil(span / (16 * width)) - 1))
            start = clip_start + self.page * 16 * width
            end = min(start + 16 * width, clip_end)
            if end > start:
                for note in clip.get_notes_extended(self.pitch, 1, start, end - start):
                    i = math.floor((note.start_time - start) / width + 1e-9)
                    if 0 <= i < 16 and start <= note.start_time < end and note.pitch == self.pitch:
                        cells[i].append(note)
            for cell in cells:
                cell.sort(key=lambda n: (n.start_time, n.note_id))
        ids = tuple(tuple(n.note_id for n in cell) for cell in cells)
        if not any(self.note_id in cell for cell in ids):
            self.note_id = None
        pages.bind(("Step", arranger, slot, clip, track, eligible, self.pitch, self.grid, start, end, ids, self.note_id))
        return slot, eligible, cells, start, end, clip_start, clip_end

    def snapshot(self, pages, song):
        slot, eligible, cells, start, end, clip_start, clip_end = self.read(pages, song)
        clip = self.clip
        arranger = bool(getattr(pages, "arranger", False))
        create = not arranger and eligible and slot is not None and not slot.has_clip
        empty_footer = ("Record or select an Arrangement MIDI clip" if arranger
                        else "Press New clip to start a pattern" if create
                        else "Select a MIDI clip in Session View")
        state = dict(mode="Step", generation=pages.generation, title="Step",
                     softKeys=[0] if create else [],
                     softLabels=["New clip"] + [""] * 7 if create else [""] * 8,
                     footer=empty_footer)
        if not clip:
            if arranger and eligible:
                from .looping import bar_length
                anchor_beat = float(song.loop_start) if (getattr(song, "loop", False) and getattr(song, "is_playing", False)) else float(song.current_song_time)
                bar = int(anchor_beat // bar_length(song)) + 1
                track = song.view.selected_track
                state.update(softKeys=[0, 1, 2], softLabels=["1 bar", "2 bars", "4 bars"] + [""] * 5,
                             title=str(track.name), subtitle="Choose a clip length",
                             footer="Create a pattern at bar %d" % bar)
            return state
        width = self.durations[self.grid]
        labels, lights, velocities = [], [], []
        selected = None
        for i, cell in enumerate(cells):
            label = "%d" % (i + 1)
            light = "off" if start + i * width >= end else "empty"
            vel = 0
            if cell:
                light = "clip"
                vel = int(max(getattr(n, "velocity", 100) for n in cell))
                if len(cell) > 1:
                    label += " ×%d" % len(cell)
                for note in cell:
                    if note.note_id == self.note_id:
                        selected, light = note, "root"
                        vel = int(getattr(note, "velocity", 100))
            labels.append(label)
            lights.append(light)
            velocities.append(vel)
        swing_val = float(getattr(song, "swing_amount", 0.0) or 0.0)
        if selected is not None:
            detail = "Selected note"
            step_rows = [
                dict(label="Velocity", value="%d" % int(selected.velocity), norm=round(selected.velocity / 127.0, 4), bipolar=False, quantized=False, disabled=False),
                dict(label="Length", value="%g beats" % round(selected.duration, 3), norm=round(min(1.0, selected.duration / max(width * 4, 0.25)), 4), bipolar=False, quantized=False, disabled=False),
                dict(label="Chance", value="%.0f%%" % (selected.probability * 100), norm=round(selected.probability, 4), bipolar=False, quantized=False, disabled=False),
                dict(label="Swing", value="%.0f%%" % (swing_val * 100), norm=round(swing_val, 4), bipolar=False, quantized=False, disabled=False),
            ]
        else:
            detail = "Tap a step to add or select it"
            step_rows = [
                dict(label="Velocity", value="—", norm=0.0, bipolar=False, quantized=False, disabled=True),
                dict(label="Length", value="—", norm=0.0, bipolar=False, quantized=False, disabled=True),
                dict(label="Chance", value="—", norm=0.0, bipolar=False, quantized=False, disabled=True),
                dict(label="Swing", value="%.0f%%" % (swing_val * 100), norm=round(swing_val, 4), bipolar=False, quantized=False, disabled=False),
            ]
        if selected is not None:
            detail = "K5 Ramp · 6 Time · 7 Human · 8 Lock %d%%" % round(self.lock_value*100)
        # Index zero is the physical bottom-left. Wire/display arrays use top-left HID order.
        hid = [(3 - i // 4) * 4 + i % 4 for i in range(16)]
        now = time.monotonic()
        running = bool(song.is_playing and clip.is_playing)
        signature = (clip, running, float(song.tempo), start, clip_start, clip_end, width)
        try:
            same_anchor = self.anchor is not None and self.anchor[0] == signature
        except (RuntimeError, TypeError):
            same_anchor = False
        if now >= self.next_anchor or not same_anchor:
            self.anchor = (signature, dict(ns=time.monotonic_ns(), beat=float(clip.playing_position) if running else start,
                                          tempo=float(song.tempo), start=clip_start, end=clip_end,
                                          pageStart=float(start), width=width, running=running))
            self.next_anchor = now + 0.12
        bar_length = song.signature_numerator * 4 / song.signature_denominator
        soft_labels = ["Page −", "Page +", "Pitch −", "Pitch +", "1/8", "1/16", "1/32", "1/16T"]
        state.update(title="%s%d (%d)" % (NOTE_NAMES[self.pitch % 12], self.pitch // 12 - 2, self.pitch),
                     subtitle="Bar %d · Page %d" % (math.floor(start / bar_length) + 1, self.page + 1),
                     softActive=[4 + self.grid],
                     pads=[labels[i] for i in hid], lights=[lights[i] for i in hid],
                     velocities=[velocities[i] for i in hid],
                     rows=step_rows,
                     softLabels=soft_labels,
                     softKeys=[0, 1, 2, 3, 4, 5, 6, 7],
                     activeBank=4 + self.grid,
                     footer=detail,
                     clock=self.anchor[1])
        return state

    def apply(self, pages, song, cmd):
        slot, eligible, cells, start, end, _, _ = self.read(pages, song)
        if cmd.get("generation") != pages.generation:
            return False
        action, index, delta = cmd["action"], cmd.get("index"), cmd.get("delta", 0)
        if action == "page.padUp":
            return True
        if action == "page.soft" and getattr(pages, "arranger", False) and not self.clip and eligible:
            from .looping import bar_length
            if index not in (0, 1, 2):
                return False
            track = song.view.selected_track
            bar = bar_length(song)
            anchor_beat = float(song.loop_start) if (getattr(song, "loop", False) and getattr(song, "is_playing", False)) else float(song.current_song_time)
            start = max(0, anchor_beat // bar * bar)
            length = (1, 2, 4)[index] * bar
            from . import arrangement
            if any(arrangement.overlaps(c, start, start + length) for c in track.arrangement_clips):
                pages.notice = "A clip is in the way · move the playhead"
                return False
            with undo_step(song):
                created = track.create_midi_clip(start, length)
            if not getattr(song, "is_playing", False):
                song.current_song_time = start
            if created is None:
                created = next((c for c in track.arrangement_clips if abs(float(c.start_time) - start) < arrangement.EPSILON), None)
            if created is not None:
                # Select it: a non-MIDI clip in Detail View would otherwise keep Step on the empty prompt.
                try:
                    song.view.detail_clip = created
                except arrangement.LIVE_ERRORS:
                    pass
            return True
        if (action == "page.soft" and index == 0 and not getattr(pages, "arranger", False) and not self.clip
                and eligible and slot is not None and not slot.has_clip):
            with undo_step(song):
                slot.create_clip(song.signature_numerator * 4 / song.signature_denominator)
            return True
        if not self.clip or type(delta) is not int:
            return False
        held = cmd.get("held", [])
        if not isinstance(held, list) or any(type(i) != int or not 0 <= i < 16 for i in held):
            return False
        steps = sorted({(3 - i // 4) * 4 + i % 4 for i in held})
        if action == "page.soft" and type(index) is int:
            if steps and 4 <= index <= 7:
                from .events import edit_notes
                width = self.durations[self.grid]
                if index == 5:
                    # Fill only empty cells between the outer pads, preserving dynamics and existing hits.
                    notes = [self.factory(pitch=self.pitch, start_time=start+j*width,
                                          duration=min(width, end-start-j*width), velocity=100)
                             for j in range(steps[0], steps[-1]+1) if not cells[j] and start+j*width < end]
                    if notes:
                        with undo_step(song):
                            self.clip.add_new_notes(tuple(notes))
                    pages.notice = "Filled %d steps" % len(notes)
                    return True
                ids = tuple(n.note_id for j in steps for n in cells[j])
                if not ids:
                    return False
                op = ("Ratchet", "", "Humanize", "Mute")[index-4]
                pages.notice = edit_notes(song, self.clip, self.clip.get_notes_by_id(ids), op, 0)
                return True
            if index == 0:
                self.page = max(0, self.page - 1)
                return True
            if index == 1:
                self.page += 1
                return True
            if index == 2:
                self.pitch = max(0, self.pitch - 1)
                return True
            if index == 3:
                self.pitch = min(127, self.pitch + 1)
                return True
            if 4 <= index <= 7:
                self.grid = index - 4
                self.page = 0
                return True
            return False
        if action == "page.swing":
            song.swing_amount = max(0, min(1, song.swing_amount + delta / 127))
            return True
        if action == "page.pitch" and type(index) is int and 0 <= index < 128:
            self.pitch = index
            return True
        if action in ("page.axis", "page.bank"):
            if cmd.get("axis") == "vertical":
                self.grid = (self.grid + delta) % len(self.durations)
                self.page = 0
            else:
                self.page += delta
            return True
        width = self.durations[self.grid]
        if action == "page.padDown" and type(index) is int and 0 <= index < 16:
            step = (3 - index // 4) * 4 + index % 4
            cell = cells[step]
            pos = start + step * width
            if pos >= end:
                return False
            if cmd.get("erase"):
                if not cell:
                    return False
                if any(n.note_id == self.note_id for n in cell):
                    target_id = self.note_id
                else:
                    target_id = cell[-1].note_id
                with undo_step(song):
                    self.clip.remove_notes_by_id((target_id,))
                if target_id == self.note_id:
                    self.note_id = None
            elif cell:
                ids = [n.note_id for n in cell]
                self.note_id = ids[(ids.index(self.note_id) + 1) % len(ids)] if self.note_id in ids else ids[0]
            else:
                if step % 2 and self.grid == 1:
                    pos += width * max(0, min(1, getattr(song, "swing_amount", 0))) / 3
                if pos >= end:
                    return False
                velocity = cmd.get("velocity", 100)
                if type(velocity) is not int:
                    velocity = 100
                velocity = max(1, min(127, velocity))
                spec = self.factory(pitch=self.pitch, start_time=pos, duration=min(width, end-pos), velocity=velocity)
                with undo_step(song):
                    self.clip.add_new_notes((spec,))
                added = self.clip.get_notes_extended(self.pitch, 1, pos, min(width, end-pos))
                self.note_id = next((n.note_id for n in added if abs(n.start_time - pos) < 1e-6), None)
            return True
        if action == "page.nudge" and type(index) is int and 0 <= index < 8:
            from .events import edit_notes, automate, clamp
            if index == 7:
                param = pages.touched_param()
                if not steps or not param or pages.arranger:
                    pages.notice = "Touch a parameter, then hold Session steps"
                    return False
                self.lock_value = clamp(self.lock_value+delta/100,0.,1.)
                spans = [(start+j*width, min(width, end-start-j*width)) for j in steps if start+j*width < end]
                if not spans:
                    return False
                pages.notice = automate(song, self.clip, param, *spans[0], self.lock_value, self.lock_value, 1,
                                        spans=spans)
                return True
            if index!=3 and (index>=4 or len(steps)>1):
                ids = tuple(n.note_id for j in steps for n in cells[j]) if steps else (self.note_id,)
                if not ids or None in ids: return False
                op = ("Velocity","Length","Chance","","Ramp","Timing","Humanize")[index]
                pages.notice = edit_notes(song,self.clip,self.clip.get_notes_by_id(ids),op,delta)
                return True
            if index == 3:
                song.swing_amount = max(0, min(1, getattr(song, "swing_amount", 0) + delta / 100))
                return True
            if self.note_id is None:
                return False
            vector = self.clip.get_notes_by_id((self.note_id,))
            if len(vector) != 1 or vector[0].note_id != self.note_id:
                return False
            note = vector[0]
            if index == 0:
                note.velocity = max(1, min(127, note.velocity + delta))
            elif index == 1:
                note.duration = max(1/128, note.duration + delta * width / 8)
            else:
                note.probability = max(0, min(1, note.probability + delta / 100))
            with undo_step(song):
                self.clip.apply_note_modifications(vector)
            return True
        return False
