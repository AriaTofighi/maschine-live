"""The Session grid uses HID order (top left first). Keys and Chords use printed pad order."""


NOTE_NAMES = ("C", "C♯", "D", "E♭", "E", "F", "F♯", "G", "A♭", "A", "B♭", "B")


def note_label(n):
    """A pad's note name as Live writes it (MIDI 60 is C3), or a dash for an unplayable pad."""
    return NOTE_NAMES[n % 12] + str(n // 12 - 2) if n >= 0 else "—"
CHROMATIC = "Chromatic"
MAJOR = [0, 2, 4, 5, 7, 9, 11]
# Used only when Live.Song.get_all_scales_ordered() is unavailable (tests, older Live).
FALLBACK_SCALES = (
    ("Major", MAJOR),
    ("Minor", [0, 2, 3, 5, 7, 8, 10]),
    ("Dorian", [0, 2, 3, 5, 7, 9, 10]),
    ("Mixolydian", [0, 2, 4, 5, 7, 9, 10]),
    ("Lydian", [0, 2, 4, 6, 7, 9, 11]),
    ("Phrygian", [0, 1, 3, 5, 7, 8, 10]),
    ("Locrian", [0, 1, 3, 5, 6, 8, 10]),
    ("Major Pentatonic", [0, 2, 4, 7, 9]),
    ("Minor Pentatonic", [0, 3, 5, 7, 10]),
)


def live_scales():
    """Live's own scale list as ((name, intervals), ...), so names written to song.scale_name always match."""
    try:
        import Live
        items = Live.Song.get_all_scales_ordered()
    except Exception:
        return FALLBACK_SCALES
    scales = []
    for item in items or ():
        name, intervals = getattr(item, "name", None), getattr(item, "intervals", None)
        try:
            if name is None:
                name, intervals = item
            intervals = [int(i) % 12 for i in intervals]
        except (TypeError, ValueError):
            continue
        if name and intervals:
            scales.append((str(name), intervals))
    return tuple(scales) or FALLBACK_SCALES


class KeyState:
    """One root and scale shared by Keys, Chords and the clip transpose fallback.

    With sync on (the default) the key lives in the Set: root = song.root_note, scale = song.scale_name and
    Chromatic = Live's Scale mode off. A new Set is C Major with Scale mode off, so the pads start on C Chromatic.
    With sync off the MK3 keeps its own copy and leaves the Set alone."""

    def __init__(self):
        self.sync = True
        self.root = 0
        self.scale_name = "Major"   # The scale Chords use, and the one Chromatic returns to.
        self.chromatic = True
        self._scales = None

    def scales(self):
        if self._scales is None:
            self._scales = live_scales()
        return self._scales

    def read(self, song):
        """(root, scale name, chromatic)."""
        if self.sync and hasattr(song, "root_note"):
            try:
                root = int(song.root_note) % 12
                name = str(getattr(song, "scale_name", "") or self.scale_name)
                chromatic = not bool(getattr(song, "scale_mode", False))
                return root, name, chromatic
            except (AttributeError, RuntimeError, TypeError, ValueError):
                pass
        return self.root, self.scale_name, self.chromatic

    def intervals(self, song, name):
        for scale, intervals in self.scales():
            if scale == name:
                return list(intervals)
        if self.sync:
            live_intervals = list(getattr(song, "scale_intervals", ()) or ())
            if live_intervals:
                return live_intervals
        return list(MAJOR)

    def write(self, song, root=None, name=None, chromatic=None):
        cur_root, cur_name, cur_chromatic = self.read(song)
        self.root = cur_root if root is None else root % 12
        self.scale_name = cur_name if name is None else name
        self.chromatic = cur_chromatic if chromatic is None else chromatic
        if not self.sync:
            return
        for prop, value, changed in (("root_note", self.root, root is not None),
                                     ("scale_name", self.scale_name, name is not None),
                                     ("scale_mode", not self.chromatic, chromatic is not None)):
            if changed:
                try:
                    setattr(song, prop, value)
                except (AttributeError, RuntimeError, TypeError, ValueError):
                    pass

    def step_root(self, song, step):
        self.write(song, root=self.read(song)[0] + step)
        return self.read(song)[0]

    def step_scale(self, song, step):
        _, name, chromatic = self.read(song)
        options = [CHROMATIC] + [scale for scale, _ in self.scales()]
        index = 0 if chromatic else (options.index(name) if name in options else 1)
        choice = options[(index + step) % len(options)]
        if choice == CHROMATIC:
            self.write(song, chromatic=True)
        else:
            self.write(song, name=choice, chromatic=False)

    def toggle_sync(self, song):
        if self.sync:
            # Keep playing in the Set's key after unlinking.
            self.root, self.scale_name, self.chromatic = self.read(song)
        self.sync = not self.sync

    def label(self, song):
        root, name, chromatic = self.read(song)
        return NOTE_NAMES[root], CHROMATIC if chromatic else name


class Launcher:
    def __init__(self):
        self.x = self.y = 0
        self.held = {}

    def release(self, pad):
        slot = self.held.pop(pad, None)
        if slot is not None:
            try:
                slot.set_fire_button_state(False)
            except (AttributeError, RuntimeError, TypeError, ValueError):
                pass

    def close(self):
        for pad in list(self.held):
            self.release(pad)

    def grid(self, song):
        tracks, scenes = list(song.visible_tracks), list(song.scenes)
        self.x = max(0, min(self.x, max(0, len(tracks) - 4)))
        self.y = max(0, min(self.y, max(0, len(scenes) - 4)))
        tracks = tracks[self.x:self.x + 4]
        scenes = scenes[self.y:self.y + 4]
        slots = []
        for i in range(16):
            col, row = i % 4, i // 4
            slot = tracks[col].clip_slots[self.y + row] if col < len(tracks) and row < len(scenes) else None
            slots.append(slot)
        return tracks, scenes, slots

    def bind(self, pages, song):
        tracks, scenes, slots = self.grid(song)
        clips = tuple(slot.clip if slot is not None and slot.has_clip else None for slot in slots)
        pages.bind(("Session", tuple(tracks), tuple(scenes), tuple(slots), clips))
        pages.set_ring((self.x, self.y, len(tracks), len(scenes), False) if tracks and scenes else None)
        return tracks, scenes, slots

    def snapshot(self, pages, song):
        tracks, scenes, slots = self.bind(pages, song)
        labels, lights, colors = [], [], []
        for idx, slot in enumerate(slots):
            track = tracks[idx % 4] if idx % 4 < len(tracks) else None
            clip = slot.clip if slot is not None and slot.has_clip else None
            if slot is None:
                label, light, color = "—", "off", 0
            elif slot.is_triggered:
                label, light, color = (str(clip.name)[:24] if clip else "Queued"), "queued", int(getattr(clip, "color", 0) or getattr(track, "color", 0) or 0)
            elif clip is None:
                label, light, color = "Empty", "empty", int(getattr(track, "color", 0) or 0)
            else:
                label = str(clip.name)[:32] or "Clip"
                light = "record" if clip.is_recording else "playing" if clip.is_playing else "clip"
                color = int(getattr(clip, "color", 0) or getattr(track, "color", 0) or 0)
            labels.append(label)
            lights.append(light)
            colors.append(color)
        scene_names = [str(s.name)[:14] or ("Scene %d" % (self.y + i + 1)) for i, s in enumerate(scenes)]
        col_names = [str(t.name)[:28] for t in tracks]
        soft_labels = [scene_names[i] if i < len(scene_names) else "" for i in range(4)] + [
            ("Stop " + col_names[i][:9]) if i < len(col_names) else "" for i in range(4)
        ]
        return dict(mode="Session", title="Session", generation=pages.generation, pads=labels, lights=lights,
                    padColors=colors,
                    columns=col_names, scenes=[str(s.name)[:28] for s in scenes],
                    columnColors=[int(getattr(t, "color", 0) or 0) for t in tracks],
                    softLabels=soft_labels,
                    footer="")

    def apply(self, pages, song, cmd):
        action = cmd["action"]
        i = cmd.get("index")
        if action == "page.padUp" and type(i) is int:
            self.release(i)
            return True
        tracks, scenes, slots = self.bind(pages, song)
        if cmd.get("generation") != pages.generation:
            return False
        step = cmd.get("delta")
        if action in ("page.axis", "page.bank") and type(step) is int:
            if cmd.get("axis") == "vertical":
                self.y += step
            else:
                self.x += step * (4 if action == "page.bank" else 1)
            return True
        if type(i) is not int or not 0 <= i < 16:
            return False
        if action == "page.soft":
            if i < len(scenes):
                if cmd.get("fine") is True:
                    from . import arrangement
                    ok, pages.notice = arrangement.stamp_scene(song, scene_index=self.y + i, bars=pages.looper_bars)
                    return ok
                scenes[i].fire()
                return True
            if 4 <= i < 4 + len(tracks):
                tracks[i - 4].stop_all_clips()
                return True
        slot = slots[i]
        if action != "page.padDown" or slot is None or slot.is_group_slot:
            return False
        if cmd.get("select") is True:
            song.view.selected_track = tracks[i % 4]
            song.view.highlighted_clip_slot = slot
            return True
        if cmd.get("erase") is True and slot.has_clip:
            try:
                slot.delete_clip()
                return True
            except (AttributeError, RuntimeError, TypeError):
                return False
        if slot.has_clip:
            slot.set_fire_button_state(True)
            self.held[i] = slot
            return True
        track = tracks[i % 4]
        if cmd.get("record") is True and track.can_be_armed and track.arm and not track.is_frozen:
            slot.fire()
            return True
        return False


class Keys:
    def __init__(self, key=None):
        self.key = key or KeyState()
        self.octave = 3

    def compute(self, song):
        root, name, chromatic = self.key.read(song)
        mode = CHROMATIC if chromatic else name
        intervals = list(range(12)) if chromatic else self.key.intervals(song, name)
        pitches = [12 * self.octave + root + 12 * (i // len(intervals)) + intervals[i % len(intervals)]
                   for i in range(16)]
        pitches = [p if 0 <= p <= 127 else -1 for p in pitches]
        def hid_note(i):
            return pitches[(3 - i // 4) * 4 + i % 4]
        notes = [hid_note(i) for i in range(16)]
        return root, mode, notes

    def snapshot(self, pages, song):
        root, mode, notes = self.compute(song)
        pages.bind(("Keys", tuple(notes), mode, self.key.sync))
        return dict(mode="Keys", title="%s %s" % (NOTE_NAMES[root], mode), subtitle="Octave %d" % self.octave,
                    generation=pages.generation, notes=notes,
                    pads=[note_label(n) for n in notes],
                    lights=["off" if n < 0 else "root" if n % 12 == root else "key" for n in notes],
                    softLabels=["Octave −", "Octave +", "Root −", "Root +", "Scale −", "Scale +", "Chords", "Sync Live"],
                    softActive=[7] if self.key.sync else [],
                    softKeys=[0, 1, 2, 3, 4, 5, 6, 7],
                    footer="")

    def apply(self, pages, song, cmd):
        self.snapshot(pages, song)
        if cmd.get("generation") != pages.generation:
            return False
        step = cmd.get("delta", 0)
        if type(step) is not int:
            return False
        if cmd["action"] == "page.bank":
            self.octave = max(0, min(10, self.octave + step))
        elif cmd["action"] == "page.axis":
            if cmd.get("axis") == "vertical":
                self.key.step_scale(song, step)
            else:
                self.key.step_root(song, step)
        elif cmd["action"] == "page.soft":
            i = cmd.get("index")
            if i == 0:
                self.octave = max(0, self.octave - 1)
            elif i == 1:
                self.octave = min(10, self.octave + 1)
            elif i in (2, 3):
                self.key.step_root(song, -1 if i == 2 else 1)
            elif i in (4, 5):
                self.key.step_scale(song, -1 if i == 4 else 1)
            elif i == 6:
                pages.mode = "Chords"
                pages.pad_mode = "Chords"
                pages.generation += 1
            elif i == 7:
                self.key.toggle_sync(song)
            else:
                return False
        else:
            return False
        return True


class Chords:
    chord_types = ("Triad", "7th", "9th", "Sus2", "Sus4", "Power")

    def __init__(self, key=None):
        self.key = key or KeyState()
        self.octave = 3
        self.chord_type = 0
        self.inversion = 0

    def compute(self, song):
        # Chromatic has no chords of its own: build them from the scale the key returns to (Live remembers it too).
        root, mode, _ = self.key.read(song)
        intervals = self.key.intervals(song, mode)
        if len(intervals) < 5:
            intervals = list(MAJOR)
        ctype = self.chord_types[self.chord_type]
        n_scale = len(intervals)

        def degree_pitch(deg):
            oct_shift, idx = divmod(deg, n_scale)
            return 12 * self.octave + root + 12 * oct_shift + intervals[idx]

        def chord_for_degree(deg):
            if ctype == "Triad":
                notes = [degree_pitch(deg), degree_pitch(deg + 2), degree_pitch(deg + 4)]
            elif ctype == "7th":
                notes = [degree_pitch(deg), degree_pitch(deg + 2), degree_pitch(deg + 4), degree_pitch(deg + 6)]
            elif ctype == "9th":
                notes = [degree_pitch(deg), degree_pitch(deg + 2), degree_pitch(deg + 4), degree_pitch(deg + 6), degree_pitch(deg + 8)]
            elif ctype == "Sus2":
                notes = [degree_pitch(deg), degree_pitch(deg + 1), degree_pitch(deg + 4)]
            elif ctype == "Sus4":
                notes = [degree_pitch(deg), degree_pitch(deg + 3), degree_pitch(deg + 4)]
            else:  # Power
                r = degree_pitch(deg)
                notes = [r, r + 7, r + 12]
            inv = self.inversion % len(notes)
            for k in range(inv):
                notes[k] += 12
            notes.sort()
            return [p for p in notes if 0 <= p <= 127]

        def chord_label(notes):
            if not notes:
                return "—"
            base = notes[0]
            intervals_up = sorted(set((n - base) % 12 for n in notes[1:]))
            name = NOTE_NAMES[base % 12]
            if ctype == "Power":
                return name + "5"
            if ctype == "Sus2":
                return name + "sus2"
            if ctype == "Sus4":
                return name + "sus4"
            third = 3 if 3 in intervals_up else (4 if 4 in intervals_up else None)
            fifth = 6 if 6 in intervals_up and 7 not in intervals_up else (8 if 8 in intervals_up and 7 not in intervals_up else 7)
            suffix = ""
            if third == 3 and fifth == 6:
                suffix = "dim"
            elif third == 3:
                suffix = "m"
            elif third == 4 and fifth == 8:
                suffix = "aug"
            if ctype in ("7th", "9th"):
                if 11 in intervals_up:
                    suffix += "maj" + ("9" if ctype == "9th" else "7")
                elif 10 in intervals_up:
                    suffix += "9" if ctype == "9th" else "7"
                elif 9 in intervals_up and suffix == "dim":
                    suffix = "dim7"
            return name + suffix

        printed_chords = [chord_for_degree(i) for i in range(16)]
        hid_chords = [printed_chords[(3 - i // 4) * 4 + i % 4] for i in range(16)]
        labels = [chord_label(ch) for ch in hid_chords]
        roots = [ch[0] if ch else -1 for ch in hid_chords]
        lights = ["off" if not ch else "root" if (ch[0] % 12 == root) else "key" for ch in hid_chords]
        return root, mode, ctype, hid_chords, roots, labels, lights

    def snapshot(self, pages, song):
        root, mode, ctype, hid_chords, roots, labels, lights = self.compute(song)
        chromatic = self.key.read(song)[2]
        pages.bind(("Chords", tuple(tuple(c) for c in hid_chords), mode, chromatic, self.key.sync,
                    self.chord_type, self.inversion))
        return dict(
            mode="Chords",
            title="%s %s" % (NOTE_NAMES[root], mode),
            subtitle="%s · Inversion %d · Octave %d%s" % (ctype, self.inversion, self.octave,
                                                          " · Keys chromatic" if chromatic else ""),
            generation=pages.generation,
            notes=roots,
            chords=hid_chords,
            pads=labels,
            lights=lights,
            softLabels=["Triad", "7th", "9th", "Sus2" if self.chord_type == 3 else "Sus4", "Inversion", "Octave", "Keys", "Device"],
            softActive=[min(self.chord_type, 3)] if self.chord_type < 5 else [],
            softKeys=[0, 1, 2, 3, 4, 5, 6, 7],
            footer="",
        )

    def apply(self, pages, song, cmd):
        self.snapshot(pages, song)
        if cmd.get("generation") != pages.generation:
            return False
        step = cmd.get("delta", 0)
        if type(step) is not int:
            return False
        if cmd["action"] == "page.bank":
            self.octave = max(1, min(7, self.octave + step))
        elif cmd["action"] == "page.axis":
            if cmd.get("axis") == "vertical":
                self.key.step_scale(song, step)
            else:
                self.key.step_root(song, step)
        elif cmd["action"] == "page.soft":
            i = cmd.get("index")
            if i == 0:
                self.chord_type = 0
            elif i == 1:
                self.chord_type = 1
            elif i == 2:
                self.chord_type = 2
            elif i == 3:
                self.chord_type = 4 if self.chord_type != 4 else 3
            elif i == 4:
                self.inversion = (self.inversion + 1) % 3
            elif i == 5:
                self.octave = 2 if self.octave >= 5 else self.octave + 1
            elif i == 6:
                pages.mode = "Keys"
                pages.pad_mode = "Keys"
                pages.generation += 1
            elif i == 7:
                pages.mode = "Device"
                pages.generation += 1
            else:
                return False
        else:
            return False
        return True
