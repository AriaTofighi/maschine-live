"""Latched grids sharing the Session input path. Selection never launches material."""

from . import arrangement as arr
from .param_io import same

NAMES = ("Intro", "Verse", "Groove", "Build", "Drop", "Break", "Chorus", "Bridge", "Outro")
LENGTHS = (1, 2, 4, 8, 16, 32)


class SongPads:
    def __init__(self):
        self.kind = ""
        self.offset = 0
        self.selected = None
        self.name = 0
        self.bars = 8

    def open(self, kind):
        self.kind = kind
        self.offset = 0
        self.selected = None

    def bind(self, pages, song):
        track = song.view.selected_track
        if self.kind == "Sections":
            items = sorted(song.cue_points, key=lambda x: x.time)
        else:
            items = list(getattr(track, "clip_slots", ()))

        self.offset = min(self.offset, max(0, (len(items) - 1) // 16 * 16))
        visible = items[self.offset : self.offset + 16]
        if self.selected is not None and not any(same(x, self.selected) for x in visible):
            self.selected = None
        if self.kind == "Sections":
            key = tuple((x, x.time) for x in items[self.offset : self.offset + 17])
        else:
            key = tuple((x, x.clip if x.has_clip else None) for x in visible)
        pages.bind((self.kind, track, key, self.offset))
        return items

    def snapshot(self, pages, song):
        items = self.bind(pages, song)
        sections = self.kind == "Sections"
        track = song.view.selected_track
        labels, lights, colors = [], [], []
        for i in range(self.offset, self.offset + 16):
            item = items[i] if i < len(items) else None
            selected = item is not None and item == self.selected
            if sections and item is not None:
                label = "%d · %s" % (arr.bar_of(song, item.time), item.name or "Section")
                state = "root" if selected else "clip"
                color = 0x3866BC
            elif item is not None and item.has_clip:
                clip = item.clip
                label = "%d · %s" % (i + 1, clip.name or "Pattern")
                state = "root" if selected else "playing" if clip.is_playing else "clip"
                color = int(clip.color)
            else:
                label, state, color = "", "off", 0
            labels.append(label[:24])
            lights.append(state)
            colors.append(0x009799 if selected else color)
        dest = arr.bar_of(song, song.loop_start if song.loop else song.current_song_time)
        if sections:
            buttons = ["Add cue", "Loop", "Jump", "Unloop", "Name ◀", NAMES[self.name], "Name ▶", "Rename"]
            headers = [
                "Sections · %d–%d" % (self.offset + 1, self.offset + 16),
                "Bar · Locator",
                "SELECT + pad to focus",
                "ERASE + pad removes cue",
            ]
        else:
            buttons = [
                "Audition",
                "Stop",
                "Copy clip",
                "Copy scene",
                "Capture",
                "%d bars" % self.bars,
                "Place clip",
                "Place row",
            ]
            headers = [
                "Patterns · " + str(track.name)[:15],
                "Slots %d–%d" % (self.offset + 1, self.offset + 16),
                "Tap to select",
                "Place at bar %d" % dest,
            ]
        return dict(
            mode="Session",
            workspace=self.kind,
            title=self.kind,
            generation=pages.generation,
            pads=labels,
            lights=lights,
            padColors=colors,
            columns=headers,
            columnColors=[0x4899CF] * 4,
            softLabels=buttons,
            softActive=[1] if sections and song.loop else [],
            softKeys=list(range(8)),
        )

    def apply(self, pages, song, cmd):
        items = self.bind(pages, song)
        if pages.generation != cmd.get("generation"):
            return False
        action, index = cmd["action"], cmd.get("index")
        if action in ("page.bank", "page.axis") and type(cmd.get("delta")) is int:
            self.offset = max(0, self.offset + 16 * cmd["delta"])
            return True
        if type(index) is not int:
            return False
        sections = self.kind == "Sections"
        if action == "page.padDown" and 0 <= index < 16:
            i = self.offset + index
            if i >= len(items):
                return False
            item = items[i]
            if sections:
                if cmd.get("erase"):
                    if song.is_playing:
                        pages.notice = "Stop before removing a locator"
                        return False
                    song.current_song_time = item.time
                    if (
                        abs(song.current_song_time - item.time) > arr.EPSILON
                        or not song.is_cue_point_selected()
                    ):
                        pages.notice = "Locator moved · try again"
                        return False
                    song.set_or_delete_cue()
                    self.selected = None
                    return True
                self.selected = item
                if not cmd.get("select"):
                    item.jump()
            else:
                if not item.has_clip:
                    pages.notice = "Empty slot"
                    return False
                song.view.highlighted_clip_slot = item
                self.selected = item
            pages.notice = item.name if sections else item.clip.name or "Pattern %d" % (i + 1)
            return True
        if action != "page.soft" or not 0 <= index < 8:
            return False
        if sections:
            if index == 0:
                if song.is_cue_point_selected():
                    pages.notice = "Locator already here"
                    return False
                song.set_or_delete_cue()
                pages.notice = "Locator added"
                return True
            if index == 3:
                song.loop = False
                return True
            if index in (4, 6):
                self.name = (self.name + index - 5) % len(NAMES)
                return True
        elif index == 4:
            song.capture_and_insert_scene()
            return True
        elif index == 5:
            self.bars = LENGTHS[(LENGTHS.index(self.bars) + 1) % len(LENGTHS)]
            return True
        if self.selected is None or self.selected not in items:
            pages.notice = "Select a pad first"
            return False
        item = self.selected
        i = items.index(item)
        if sections:
            if index == 1:
                end = items[i + 1].time if i + 1 < len(items) else song.song_length
                if end <= item.time:
                    pages.notice = "Add an end locator"
                    return False
                song.loop_start = item.time
                song.loop_length = end - item.time
                song.loop = True
            elif index == 2:
                item.jump()
            else:
                item.name = NAMES[self.name]
            return True
        track = song.view.selected_track
        if not item.has_clip:
            return False
        if index == 0:
            item.fire()
        elif index == 1:
            track.stop_all_clips()
        elif index == 2:
            track.duplicate_clip_slot(i)
        elif index == 3:
            song.duplicate_scene(i)
        else:
            ok, pages.notice = arr.stamp_scene(
                song, i, only_track=track if index == 6 else None, explicit_bars=self.bars
            )
            return ok
        return True
