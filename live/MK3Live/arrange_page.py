"""Windowed Arrangement overview. Positions are quarter-note beats."""
import json
from itertools import islice
from . import arrangement
from .clip_view import PlayheadAnchor, is_armed
from .looping import bar_length, LENGTHS


class ArrangePage:
    zooms = (4, 8, 16, 32)
    row_counts = (4, 6, 8)   # D6 cycles the Arrangement's track rows; GROUP A–H reach 8 tracks.

    def __init__(self):
        self.track_offset = 0
        self.view_start = 0.
        self.view_bars = 8
        self.wide = False
        self.rows = 4
        self.anchor = PlayheadAnchor()
        self.last_target_range = None

    @property
    def dense(self):
        return self.rows > 4

    @dense.setter
    def dense(self, value):
        self.rows = 6 if value else 4

    def visible_tracks(self, song):
        tracks = list(song.visible_tracks)
        count = self.rows
        selected = song.view.selected_track
        if selected in tracks:
            index = tracks.index(selected)
            self.track_offset = min(index, max(self.track_offset, index-count+1))
        self.track_offset = max(0, min(self.track_offset, len(tracks)-count))
        return tracks[self.track_offset:self.track_offset+count]

    def visible_clips(self, track, bar):
        end = self.view_start + self.view_bars * (2 if self.wide else 1) * bar
        return (clip for clip in getattr(track, "arrangement_clips", ())
                if clip.end_time > self.view_start and clip.start_time < end)

    def reveal(self, clip, bar, span=None):
        """Scroll to `clip`, bar-aligned, only when it is outside the window."""
        span = span or self.view_bars * (2 if self.wide else 1) * bar
        if clip.end_time <= self.view_start or clip.start_time >= self.view_start + span:
            self.view_start = max(0., clip.start_time // bar * bar)

    def show(self, song, clip):
        """Bring a clip the player stepped to or moved into view. Follow would pull the view straight back."""
        bar = bar_length(song)
        span = self.view_bars * (2 if self.wide else 1) * bar
        if clip.end_time <= self.view_start or clip.start_time >= self.view_start + span:
            if song.view.follow_song:
                song.view.follow_song = False
            self.reveal(clip, bar, span)

    def snapshot(self, pages, song):
        bar = bar_length(song)
        beat = float(song.current_song_time)
        span = self.view_bars * (2 if self.wide else 1) * bar
        if song.is_playing and song.view.follow_song and not self.view_start <= beat < self.view_start+span:
            self.view_start = max(0., beat // span * span)
        tracks = self.visible_tracks(song)
        selected_track = song.view.selected_track
        # Reveal only an explicit selection. The playhead fallback must not undo a manual scroll.
        selected = arrangement.selected_clip(song)
        target = selected or arrangement.clip_at(song, selected_track)
        selected_range = (selected_track, selected.start_time, selected.end_time) if selected is not None else None
        previous, self.last_target_range = self.last_target_range, selected_range
        try:
            changed = selected_range != previous
        except (RuntimeError, TypeError):
            changed = True   # The remembered track was deleted: its wrapper raises when compared.
        if changed and selected is not None:
            self.reveal(selected, bar, span)
        # The target is not part of the binding: a playhead crossing clips must not restart knob gestures.
        # clip.mute and clip.move carry the target's range instead.
        pages.bind(("Arrange", tuple(tracks), self.view_bars, self.wide, self.rows))
        rows = []
        for track in tracks:
            clips = []
            is_selected = track == selected_track
            visible = list(islice(self.visible_clips(track, bar), 32))
            if (len(visible) == 32 and is_selected and target is not None
                    and target.end_time > self.view_start and target.start_time < self.view_start + span
                    and target not in visible):
                visible[-1] = target
            for c in visible:
                # Limit escaped wire bytes as well as characters (emoji can cost 12 bytes).
                label = str(c.name)[:16]
                if not label.isascii():
                    while len(json.dumps(label)) > 50:
                        label = label[:-1]
                clips.append([round(c.start_time, 3), round(c.end_time, 3), label, int(c.color), int(c.is_midi_clip),
                              bool(getattr(c, "muted", False)), is_selected and target is not None and c == target])
            rows.append(dict(name=str(track.name)[:24], color=int(track.color), selected=is_selected,
                             mute=bool(track.mute), solo=bool(track.solo), arm=is_armed(track), clips=clips))
        loop = (bool(song.loop), float(song.loop_start), float(song.loop_length))
        data = dict(self.anchor.read(loop, beat, bool(song.is_playing), float(song.tempo)),
                    viewStart=self.view_start, viewBars=self.view_bars, bar=bar, wide=self.wide, dense=self.dense, rows=self.rows,
                    totalTracks=len(song.visible_tracks), trackOffset=self.track_offset, loopOn=loop[0],
                    loopStart=loop[1], loopLength=loop[2], recording=bool(song.is_playing and song.record_mode),
                    tracks=rows, targetLabel=arrangement.target_label(song, target))
        if target is not None:
            # The host names this range in clip.mute and clip.move, even when the clip is scrolled out of view.
            data.update(targetStart=round(float(target.start_time), 3), targetEnd=round(float(target.end_time), 3))
        active = [i for i, n in enumerate(LENGTHS) if song.loop and song.loop_length == n*bar]
        active.extend(i for i, flag in ((4, self.wide), (5, self.dense), (6, song.loop)) if flag)
        subtitle = "Bars %d–%d" % (1+self.view_start//bar, (self.view_start+span)//bar)
        if song.loop:
            subtitle += " · Loop " + arrangement.span(song)
        return dict(mode="Arrange", generation=pages.generation, title="Arrangement",
                    subtitle=subtitle,
                    arrange=data, softLabels=["1 bar", "2 bars", "4 bars", "8 bars", "Split" if self.wide else "Wide",
                                              "%d Trk" % self.rows, "Loop", "Playhead"],
                    softActive=active, softKeys=list(range(8)))

    def apply(self, pages, song, cmd):
        if cmd.get("generation") != pages.generation:
            return False
        action, index, delta = cmd["action"], cmd.get("index"), cmd.get("delta", 0)
        if type(delta) is not int or abs(delta) > 1024:
            return False
        if action == "page.nudge" and type(index) is not int:
            return False
        if action == "page.soft" and type(index) is int and 0 <= index < 8:
            if index < 4:
                arrangement.length(song, LENGTHS[index])
                pages.looper_bars = LENGTHS[index]
            elif index == 4:
                self.wide = not self.wide
            elif index == 5:
                self.rows = self.row_counts[(self.row_counts.index(self.rows) + 1) % len(self.row_counts)]
            elif index == 6:
                arrangement.toggle_loop(song)
            else:
                arrangement.at_playhead(song, pages.looper_bars)
        elif action == "page.push":
            song.view.follow_song = not song.view.follow_song
        elif action == "page.axis" and cmd.get("axis") == "vertical":
            tracks = list(song.visible_tracks)
            if tracks:
                current = tracks.index(song.view.selected_track) if song.view.selected_track in tracks else 0
                song.view.selected_track = tracks[max(0, min(len(tracks)-1, current+delta))]
        elif (action == "page.bank" or action == "page.axis" and cmd.get("axis") == "horizontal" and not cmd.get("tilt")
              or action == "page.nudge" and index == 5):
            if delta and song.view.follow_song:
                song.view.follow_song = False
            bars = self.view_bars//2 if action == "page.bank" else 1
            self.view_start = max(0., self.view_start + delta*bar_length(song)*bars)
        elif action == "page.axis" and cmd.get("axis") == "horizontal" and cmd.get("tilt") is True:
            clips = sorted(getattr(song.view.selected_track, "arrangement_clips", ()), key=lambda clip: clip.start_time)
            if not clips or not delta:
                return False
            current = arrangement.timeline_target(song)
            if current in clips:
                i = clips.index(current) + delta
            else:
                # Nothing selected: step from the playhead to the next or previous clip.
                t = float(song.current_song_time)
                later = [n for n, c in enumerate(clips) if c.start_time >= t - arrangement.EPSILON]
                earlier = [n for n, c in enumerate(clips) if c.start_time < t - arrangement.EPSILON]
                if delta > 0:
                    i = later[0] + delta - 1 if later else len(clips)
                else:
                    i = earlier[-1] + delta + 1 if earlier else -1
            if not 0 <= i < len(clips):
                i = max(0, min(len(clips)-1, i))
            song.view.detail_clip = clips[i]
            self.show(song, clips[i])
        elif action == "page.nudge" and index == 4:
            self.view_bars = self.zooms[max(0, min(len(self.zooms)-1, self.zooms.index(self.view_bars)+delta))]
        elif action == "page.nudge" and 0 <= index < 4:
            handlers = (arrangement.move_brace, arrangement.move_start, arrangement.move_end, arrangement.scrub_playhead)
            handlers[index](song, delta, cmd.get("fine") is True)
            if index == 3:
                self.anchor = PlayheadAnchor()
        else:
            return False
        return True
