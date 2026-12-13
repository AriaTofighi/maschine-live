"""Windowed Arrangement overview. Positions are quarter-note beats."""
import json
import time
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
        self.displayed_track = None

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

    def reveal_range(self, song, start, length=0.0):
        """Scroll to `[start, start + length)` when it sits outside the current Arrangement window."""
        bar = bar_length(song)
        span = self.view_bars * (2 if self.wide else 1) * bar
        end = float(start) + max(0.0, float(length))
        if end <= self.view_start or float(start) >= self.view_start + span:
            if getattr(song, "is_playing", False) and getattr(song.view, "follow_song", False):
                song.view.follow_song = False
            self.view_start = max(0., (float(start) // bar) * bar)

    def show(self, song, clip):
        """Bring a clip the player stepped to or moved into view. Follow would pull the view straight back."""
        bar = bar_length(song)
        span = self.view_bars * (2 if self.wide else 1) * bar
        if clip.end_time <= self.view_start or clip.start_time >= self.view_start + span:
            if song.view.follow_song:
                song.view.follow_song = False
            self.reveal(clip, bar, span)

    def _extra_params(self, pages, song):
        """Knobs 7 & 8: selected track Volume and first enabled Instrument/Device parameter (or Pan)."""
        track = getattr(song.view, "selected_track", None)
        mixer = getattr(track, "mixer_device", None) if track is not None else None
        vol = getattr(mixer, "volume", None)
        param8, label8 = None, ""
        if track is not None:
            from .sound import instrument
            dev = instrument(track)
            if dev is not None:
                try:
                    banks = pages.device_bank_list(dev)
                except arrangement.LIVE_ERRORS:
                    banks = []
                if banks and banks[0][1]:
                    param8 = next((p for p in banks[0][1] if p is not None and getattr(p, "is_enabled", True)), None)
                    if param8 is not None:
                        label8 = str(getattr(param8, "name", "") or "")[:12]
            if param8 is None:
                param8 = getattr(mixer, "panning", None)
                if param8 is not None:
                    label8 = "Pan"
        return (vol, "Vol"), (param8, label8)

    def _format_param(self, pages, param):
        if param is None:
            return "—"
        try:
            if not getattr(param, "is_enabled", True):
                return "Disabled"
            return str(pages.format_value(param))[:16]
        except arrangement.LIVE_ERRORS:
            return "—"

    def snapshot(self, pages, song):
        bar = bar_length(song)
        beat = float(song.current_song_time)
        span = self.view_bars * (2 if self.wide else 1) * bar
        if song.is_playing and song.view.follow_song and not self.view_start <= beat < self.view_start+span:
            self.view_start = max(0., beat // span * span)
        all_visible = list(song.visible_tracks)
        tracks = self.visible_tracks(song)
        selected_track = self.displayed_track = song.view.selected_track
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
        (vol_param, vol_label), (param8, label8) = self._extra_params(pages, song)
        # The target is not part of the binding: a playhead crossing clips must not restart knob gestures.
        # clip.mute and clip.move carry the target's range instead.
        pages.bind(("Arrange", tuple(tracks), self.view_bars, self.wide, self.rows, selected_track, vol_param, param8))
        group_offset = int(getattr(pages, "group_offset", 0) or 0)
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
                loop_len = 0.0
                if getattr(c, "looping", False):
                    loop_len = round(max(0.0, float(getattr(c, "loop_end", 0.0) or 0.0) - float(getattr(c, "loop_start", 0.0) or 0.0)), 3)
                clips.append([round(c.start_time, 3), round(c.end_time, 3), label, int(c.color), int(c.is_midi_clip),
                              bool(getattr(c, "muted", False)), is_selected and target is not None and c == target, loop_len])
            row = dict(name=str(track.name)[:24], color=int(track.color), selected=is_selected,
                       mute=bool(track.mute), solo=bool(track.solo), arm=is_armed(track), clips=clips)
            try:
                t_idx = all_visible.index(track)
                if group_offset <= t_idx < group_offset + 8:
                    row["group"] = "ABCDEFGH"[t_idx - group_offset]
            except ValueError:
                pass
            rows.append(row)
        loop = (bool(song.loop), float(song.loop_start), float(song.loop_length))
        beat_in_bar = int((beat % bar) // 1) + 1 if bar > 0 else 1
        end_bar = arrangement.bar_of(song, loop[1] + max(0.0, loop[2] - 0.001))
        knobs = [
            ["Position", "Bar %d" % arrangement.bar_of(song, loop[1])],
            ["Start", "Bar %d" % arrangement.bar_of(song, loop[1])],
            ["End", "Bar %d" % end_bar],
            ["Playhead", "%d.%d" % (arrangement.bar_of(song, beat), beat_in_bar)],
            ["Zoom", "%d bars" % (self.view_bars * (2 if self.wide else 1))],
            ["Scroll", "Bars %d–%d" % (1 + self.view_start // bar, (self.view_start + span) // bar)],
            [vol_label, self._format_param(pages, vol_param)],
            [label8, self._format_param(pages, param8)],
        ]
        cues = [[round(t, 3), name] for t, name in arrangement.cue_points(song)[:32]]
        loop_wrap = loop[2] if loop[0] and loop[2] > 0 else None
        data = dict(self.anchor.read(loop, beat, bool(song.is_playing), float(song.tempo), wrap=loop_wrap),
                    viewStart=self.view_start, viewBars=self.view_bars, bar=bar, wide=self.wide, dense=self.dense, rows=self.rows,
                    totalTracks=len(all_visible), trackOffset=self.track_offset, loopOn=loop[0],
                    loopStart=loop[1], loopLength=loop[2], recording=bool(song.is_playing and song.record_mode),
                    tracks=rows, targetLabel=arrangement.target_label(song, target),
                    cues=cues, knobs=knobs)
        if target is not None:
            # The host names this range in clip.mute and clip.move, even when the clip is scrolled out of view.
            data.update(targetStart=round(float(target.start_time), 3), targetEnd=round(float(target.end_time), 3))
        back_to_arr = bool(getattr(song, "back_to_arranger", False))
        active = [i for i, flag in ((4, self.wide), (5, self.dense), (6, song.loop), (7, back_to_arr)) if flag]
        subtitle = "Bars %d–%d" % (1+self.view_start//bar, (self.view_start+span)//bar)
        if song.loop:
            subtitle += " · Loop " + arrangement.span(song)
        return dict(mode="Arrange", generation=pages.generation, title="Arrangement",
                    subtitle=subtitle,
                    arrange=data, softLabels=["Fit Loop", "◀ Cue", "Cue ▶", "Set Cue",
                                              "Wide", "%d rows" % self.rows,
                                              "Loop", "◀ Arrangement" if back_to_arr else "Playhead"],
                    softActive=active, softKeys=list(range(8)))

    def apply(self, pages, song, cmd):
        if cmd.get("generation") != pages.generation:
            return False
        action, index, delta = cmd["action"], cmd.get("index"), cmd.get("delta", 0)
        if type(delta) is not int or abs(delta) > 1024:
            return False
        if action in ("page.touch", "page.release", "page.held", "page.nudge") and type(index) is not int:
            return False
        if action in ("page.touch", "page.release", "page.held") and index in (6, 7):
            (vol_param, _), (param8, _) = self._extra_params(pages, song)
            param = vol_param if index == 6 else param8
            token = cmd.get("gesture")
            touch = pages.gestures.get(index)
            if action == "page.touch" and token:
                pages.end(index)
                pages.gestures[index] = (token, None, time.monotonic() + 0.75)
                if param is not None:
                    pages.last_param = (param, time.monotonic())
                return True
            if token and (not touch or touch[0] != token):
                return False
            if action == "page.release" and token:
                pages.end(index)
                return True
            if action == "page.held" and token:
                pages.gestures[index] = (token, touch[1], time.monotonic() + 0.75)
                return True
            return False
        if action == "page.nudge" and index in (6, 7):
            (vol_param, _), (param8, _) = self._extra_params(pages, song)
            param = vol_param if index == 6 else param8
            if param is None or not getattr(param, "is_enabled", True):
                return False
            from .pages import nudge
            token = cmd.get("gesture")
            touch = pages.gestures.get(index)
            if token and (not touch or touch[0] != token):
                return False
            pages.last_param = (param, time.monotonic())
            if touch and token and touch[1] is None:
                param.begin_gesture()
                pages.gestures[index] = (token, param, time.monotonic() + 0.75)
            return nudge(param, delta, cmd.get("fine") is True)
        if action == "page.soft" and type(index) is int and 0 <= index < 8:
            if index == 7 and cmd.get("fine") is True:
                ok, pages.notice = arrangement.duplicate_section(song, at_playhead=True)
                if ok:
                    self.reveal_range(song, song.loop_start, song.loop_length)
                return ok
            if index == 0:
                target = arrangement.timeline_target(song)
                ok, pages.notice = arrangement.fit_loop_to_clip(song, target)
                if ok:
                    self.reveal_range(song, song.loop_start, song.loop_length)
                return ok
            if index in (1, 2):
                ok, pages.notice = arrangement.jump_cue(song, -1 if index == 1 else 1)
                if ok:
                    self.reveal_range(song, song.current_song_time)
                return ok
            if index == 3:
                ok, pages.notice = arrangement.set_cue(song)
                return ok
            if index == 4:
                self.wide = not self.wide
            elif index == 5:
                self.rows = self.row_counts[(self.row_counts.index(self.rows) + 1) % len(self.row_counts)]
            elif index == 6:
                ok, pages.notice = arrangement.toggle_loop(song)
                return ok
            else:
                if getattr(song, "back_to_arranger", False):
                    song.back_to_arranger = False
                    pages.notice = "Back to Arrangement"
                    return True
                ok, pages.notice = arrangement.at_playhead(song, pages.looper_bars)
                if ok:
                    self.reveal_range(song, song.loop_start, song.loop_length)
                return ok
        elif action == "page.push":
            if cmd.get("fine") is True:
                ok, pages.notice = arrangement.fit_loop_to_clip(song, arrangement.timeline_target(song))
                if ok:
                    self.reveal_range(song, song.loop_start, song.loop_length)
                return ok
            song.view.follow_song = not song.view.follow_song
        elif action == "page.axis" and cmd.get("axis") == "vertical":
            tracks = list(song.visible_tracks)
            if tracks:
                current = tracks.index(song.view.selected_track) if song.view.selected_track in tracks else 0
                song.view.selected_track = tracks[max(0, min(len(tracks)-1, current+delta))]
        elif action == "page.bank" and cmd.get("fine") is True:
            if delta:
                ok, pages.notice = arrangement.jump_cue(song, -1 if delta < 0 else 1)
                if ok:
                    self.reveal_range(song, song.current_song_time)
                return ok
            return False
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
            bar = bar_length(song)
            mult = 2 if self.wide else 1
            old_span = self.view_bars * mult * bar
            new_bars = self.zooms[max(0, min(len(self.zooms)-1, self.zooms.index(self.view_bars)+delta))]
            if new_bars != self.view_bars:
                beat = float(song.current_song_time)
                target = arrangement.timeline_target(song)
                if self.view_start <= beat < self.view_start + old_span:
                    anchor = beat
                elif (target is not None and float(target.end_time) > self.view_start
                      and float(target.start_time) < self.view_start + old_span):
                    anchor = float(target.start_time)
                elif (getattr(song, "loop", False)
                      and float(song.loop_start) + float(song.loop_length) > self.view_start
                      and float(song.loop_start) < self.view_start + old_span):
                    anchor = float(song.loop_start)
                else:
                    anchor = self.view_start
                frac = max(0.0, min(1.0, (anchor - self.view_start) / max(bar, old_span)))
                self.view_bars = new_bars
                new_span = new_bars * mult * bar
                self.view_start = max(0.0, round((anchor - frac * new_span) / bar) * bar)
        elif action == "page.nudge" and 0 <= index < 4:
            handlers = (arrangement.move_brace, arrangement.move_start, arrangement.move_end, arrangement.scrub_playhead)
            handlers[index](song, delta, cmd.get("fine") is True)
            if index == 3:
                self.anchor = PlayheadAnchor()
                self.reveal_range(song, song.current_song_time)
            else:
                self.reveal_range(song, song.loop_start, song.loop_length)
        else:
            return False
        return True
