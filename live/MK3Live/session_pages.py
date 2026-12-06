"""The Session grid uses HID order (top left first). Keys use printed pad order."""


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
        labels, lights = [], []
        for slot in slots:
            clip = slot.clip if slot is not None and slot.has_clip else None
            if slot is None:
                label, light = "—", "off"
            elif slot.is_triggered:
                label, light = "Queued", "queued"
            elif clip is None:
                label, light = "Empty", "empty"
            else:
                label = str(clip.name)[:32] or "Clip"
                light = "record" if clip.is_recording else "playing" if clip.is_playing else "clip"
            labels.append(label)
            lights.append(light)
        return dict(mode="Session", title="Session", generation=pages.generation, pads=labels, lights=lights,
                    columns=[str(t.name)[:28] for t in tracks], scenes=[str(s.name)[:28] for s in scenes],
                    footer="1–4: launch scene · 5–8: stop track · REC + empty: record")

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
                scenes[i].fire()
                return True
            if 4 <= i < 4 + len(tracks):
                tracks[i - 4].stop_all_clips()
                return True
        slot = slots[i]
        if action != "page.padDown" or slot is None or slot.is_group_slot:
            return False
        if slot.has_clip:
            slot.set_fire_button_state(True)
            self.held[i] = slot
            return True
        track = tracks[i % 4]
        if (cmd.get("record") is True or cmd.get("fine") is True) and track.can_be_armed and track.arm and not track.is_frozen:
            slot.fire()
            return True
        return False


class Keys:
    scales = ("Live", "Chromatic", "Major", "Minor")
    def __init__(self):
        self.root_offset = 0
        self.octave = 3
        self.scale = 0

    def snapshot(self, pages, song):
        root = (int(getattr(song, "root_note", 0)) + self.root_offset) % 12
        mode = self.scales[self.scale]
        intervals = {"Major": [0,2,4,5,7,9,11], "Minor": [0,2,3,5,7,8,10]}.get(mode, list(range(12)))
        if mode == "Live" and getattr(song, "scale_mode", False):
            intervals = list(song.scale_intervals) or intervals
        pitches = [12 * self.octave + root + 12 * (i // len(intervals)) + intervals[i % len(intervals)]
                   for i in range(16)]
        pitches = [p if 0 <= p <= 127 else -1 for p in pitches]
        pages.bind(("Keys", tuple(pitches), self.scale))
        names = ("C","C♯","D","E♭","E","F","F♯","G","A♭","A","B♭","B")
        def hid_note(i):
            return pitches[(3 - i // 4) * 4 + i % 4]
        notes = [hid_note(i) for i in range(16)]
        return dict(mode="Keys", title="Keys · %s · %s" % (names[root], mode),
                    generation=pages.generation, notes=notes,
                    pads=[names[n % 12] + str(n // 12 - 2) if n >= 0 else "—" for n in notes],
                    lights=["off" if n < 0 else "root" if n % 12 == root else "key" for n in notes],
                    footer="Arrows: octave · 4D: root · Up/down: scale")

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
                self.scale = (self.scale + step) % len(self.scales)
            else:
                self.root_offset = (self.root_offset + step) % 12
        else:
            return False
        return True
