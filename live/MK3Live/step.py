"""Read one MIDI lane and edit only explicit Live note IDs."""
from contextlib import contextmanager
import math
import time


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
        self.anchor = None
        self.next_anchor = 0

    def read(self, pages, song):
        slot = song.view.highlighted_clip_slot
        track = song.view.selected_track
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
        if clip:
            self.page = max(0, min(self.page, math.ceil((clip.loop_end - clip.loop_start) / (16 * width)) - 1))
            start = clip.loop_start + self.page * 16 * width
            end = min(start + 16 * width, clip.loop_end)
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
        pages.bind(("Step", slot, clip, track, eligible, self.pitch, self.grid, start, end, ids, self.note_id))
        return slot, eligible, cells, start, end

    def snapshot(self, pages, song):
        slot, eligible, cells, start, end = self.read(pages, song)
        clip = self.clip
        create = eligible and slot is not None and not slot.has_clip
        state = dict(mode="Step", generation=pages.generation, title="Step · select a looping MIDI clip",
                     softKeys=[0] if create else [],
                     softLabels=["Create Clip"] + [""] * 7 if create else [""] * 8,
                     footer="Button 1: Create clip" if create else "Select an editable MIDI Session clip")
        if not clip:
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
                label += " •" + (str(len(cell)) if len(cell) > 1 else "")
                for note in cell:
                    if note.note_id == self.note_id:
                        selected, light = note, "root"
                        vel = int(getattr(note, "velocity", 100))
            labels.append(label)
            lights.append(light)
            velocities.append(vel)
        swing_val = float(getattr(song, "swing_amount", 0.0) or 0.0)
        if selected is not None:
            detail = "ID %d · vel %d · %.3f beats · %.0f%%" % (selected.note_id, selected.velocity,
                                                                 selected.duration, selected.probability * 100)
            step_rows = [
                dict(label="Velocity", value="%d" % int(selected.velocity), norm=round(selected.velocity / 127.0, 4), bipolar=False, quantized=False, disabled=False),
                dict(label="Length", value="%.2f bt" % selected.duration, norm=round(min(1.0, selected.duration / max(width * 4, 0.25)), 4), bipolar=False, quantized=False, disabled=False),
                dict(label="Prob", value="%.0f%%" % (selected.probability * 100), norm=round(selected.probability, 4), bipolar=False, quantized=False, disabled=False),
                dict(label="Swing", value="%.0f%%" % (swing_val * 100), norm=round(swing_val, 4), bipolar=False, quantized=False, disabled=False),
            ]
        else:
            detail = "Pad: add/select · Erase + pad: remove · Select + pad: pitch"
            step_rows = [
                dict(label="Velocity", value="—", norm=0.0, bipolar=False, quantized=False, disabled=True),
                dict(label="Length", value="—", norm=0.0, bipolar=False, quantized=False, disabled=True),
                dict(label="Prob", value="—", norm=0.0, bipolar=False, quantized=False, disabled=True),
                dict(label="Swing", value="%.0f%%" % (swing_val * 100), norm=round(swing_val, 4), bipolar=False, quantized=False, disabled=False),
            ]
        # Index zero is the physical bottom-left. Wire/display arrays use top-left HID order.
        hid = [(3 - i // 4) * 4 + i % 4 for i in range(16)]
        now = time.monotonic()
        running = bool(song.is_playing and clip.is_playing)
        signature = (clip, running, float(song.tempo), start, clip.loop_start, clip.loop_end, width)
        try:
            same_anchor = self.anchor is not None and self.anchor[0] == signature
        except (RuntimeError, TypeError):
            same_anchor = False
        if now >= self.next_anchor or not same_anchor:
            self.anchor = (signature, dict(ns=time.monotonic_ns(), beat=float(clip.playing_position) if running else start,
                                          tempo=float(song.tempo), start=float(clip.loop_start), end=float(clip.loop_end),
                                          pageStart=float(start), width=width, running=running))
            self.next_anchor = now + 0.12
        bar_length = song.signature_numerator * 4 / song.signature_denominator
        soft_labels = ["Page ◀", "Page ▶", "Pitch -", "Pitch +", "1/8", "1/16", "1/32", "1/16T"]
        state.update(title="Step · %d · %s · bar %d · page %d" %
                     (self.pitch, self.grids[self.grid], math.floor(start / bar_length) + 1, self.page + 1),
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
        slot, eligible, cells, start, end = self.read(pages, song)
        if cmd.get("generation") != pages.generation:
            return False
        action, index, delta = cmd["action"], cmd.get("index"), cmd.get("delta", 0)
        if action == "page.padUp":
            return True
        if action == "page.soft" and index == 0 and eligible and slot is not None and not slot.has_clip:
            with undo_step(song):
                slot.create_clip(song.signature_numerator * 4 / song.signature_denominator)
            return True
        if not self.clip or type(delta) is not int:
            return False
        if action == "page.soft" and type(index) is int:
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
        if action == "page.nudge" and index in (0, 1, 2, 3):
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
