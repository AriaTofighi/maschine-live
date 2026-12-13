"""All Live object references belong to the control-surface thread."""
from collections import OrderedDict, deque
from dataclasses import dataclass
from typing import Optional
import queue
import time

from .clip_ops import scene_slot, ClipOps, resolve_edit_clip
from .clip_view import ClipViewReader, PLAYHEAD_REFRESH_INTERVAL, can_show_clip_view
from .interop import LIVE_ERRORS, same, undo_step
from .browser import NOT_INDEXED
from .looping import bar_length, clip_name
from . import arrangement, devices
from .drums import arm_performance, DrumControls, can_make_playable, create_playable_midi_track, group_slot, make_playable, performance_route, visible_rack
from .pages import Pages
from .parameters import ParameterGestures
from .sound import PAD_PAGES
from .listeners import StateListeners
from .session_pages import note_label
from . import __version__


# Shown on the MK3 screens when a command can't run and the handler gave no reason of its own.
FAILURE_MESSAGES = {
    "transport.record": "Arm a track to record",
    "transport.capture": "Nothing to capture yet. Play something first.",
    "clip.quantize": "Select a MIDI clip to quantize",
    "clip.duplicate": "Select a clip to duplicate",
    "clip.nudge": "Select a MIDI clip to nudge",
    "clip.clear": "Select a MIDI clip to clear",
    "clip.clear_auto": "Couldn’t clear automation on this clip",
    "clip.copy": "Select a MIDI clip to copy",
    "clip.paste": "Couldn’t paste into this destination",
    "clip.transpose": "Select a MIDI clip to transpose",
    "clip.create": "Select an empty slot on a MIDI track",
    "device.lock": "No device to lock",
    "edit.drums": "No single track with that name",
    "perform.set": "No device parameter for the strip",
    "track.arm": "This track can't be armed",
    "track.delete": "No track on that group button",
    "track.delete_selected": "Select an audio or MIDI track to delete",
    "track.duplicate": "No track on that group button",
    "track.new_audio": "Live can't create an audio track here",
    "transport.retry_take": "Not recording",
    "view.toggle_arranger": "Can't switch views",
}


@dataclass
class CommandResult:
    ok: bool = False
    message: Optional[str] = None
    retry: bool = False

    def fields(self, action):
        message = self.message
        if not message and not self.ok and isinstance(action, str):
            message = FAILURE_MESSAGES.get(action)
        fields = dict(ok=self.ok)
        if message:
            fields["message"] = message[:96]
        if self.retry and not self.ok:
            fields["retry"] = True
        return fields


class Transport:
    def __init__(self, highlight=None, browser=None, library_config=None, application=None, log=None, defer_loads=False):
        self.pages = Pages(highlight, browser, library_config, application, log=log, defer_loads=defer_loads)
        self.application = application
        self.session = None
        self.timing = ""
        self.last_id = 0
        self.results = OrderedDict()
        self.previous = None
        self.next_state = 0
        self.drum_controls = DrumControls()
        self.drums = None
        self.keys_routing_notice = ""
        # ((start, end) the host named, clip it became): lets a quick second Shift+move name the pre-move range.
        self.pending_move = None
        self.moved_from = None
        self.listeners = StateListeners()
        self.reconcile_at = 0
        self.listener_binding = None
        self.track = None
        self.track_offset = 0
        self.generation = 0
        self.volume = ParameterGestures()
        self.auto_punch = None
        self.queue_wait_ms = deque(maxlen=512)
        self.clip_ops = ClipOps()
        self.clip_reader = ClipViewReader()
        self.next_timeline = None
        self.looper = self.pages.looper
        self.next_take = 0.0
        # Optional explanation for the last command, shown briefly on the MK3 screens.
        self.last_result = CommandResult()
        self.route_track = None
        self.can_make_playable = False
        self.route_broken = False
        self.track_pad_modes = []

    def end_touch(self):
        self.volume.end(0)

    def end_auto_punch(self):
        # Only undo an arm change made by this gesture.
        punch, self.auto_punch = self.auto_punch, None
        if punch:
            try:
                punch[0].session_automation_record = False
            except LIVE_ERRORS:
                pass

    def disconnect(self):
        self.end_auto_punch()
        try:
            self.end_touch()
        finally:
            self.listeners.disconnect()
            self.listener_binding = None
            self.drums = None
            self.pages.disconnect()
            self.pending_move = self.moved_from = None
            self.session = None
            self.track = None
            self.track_offset = 0
            self.results.clear()
            self.drum_controls = DrumControls()
            self.clip_ops = ClipOps()
            self.clip_reader = ClipViewReader()
            self.next_timeline = None
            self.next_take = 0.0
            self.last_result = CommandResult()
            self.route_track = None
            self.can_make_playable = False
            self.route_broken = False
            self.track_pad_modes.clear()

    def bind(self, track):
        try:
            same = track == self.track
        except (RuntimeError, TypeError):
            same = False
        if not same:
            self.end_touch()
            self.track = track
            self.pages.rack_stack.clear()
            self.generation += 1

    def _visible_tracks(self, song):
        tracks = getattr(song, "visible_tracks", None)
        if tracks is None:
            tracks = getattr(song, "tracks", None)
        return list(tracks) if tracks else []

    def _delete_track_index(self, song, result, index):
        """ERASE + GROUP A–H: delete that track of the current 8-track bank. Live's Undo brings it back."""
        visible = self._visible_tracks(song)
        pos = self.track_offset + index
        if not (0 <= pos < len(visible)):
            return False
        return self._delete_track(song, result, visible[pos])

    def _delete_track(self, song, result, target):
        """Delete one audio or MIDI track (not a return or the master), as one undo step."""
        tracks = list(getattr(song, "tracks", ()) or ())
        if target not in tracks or not callable(getattr(song, "delete_track", None)):
            return False
        if len(tracks) < 2:
            result.message = "Live needs at least one track"
            return False
        name = str(getattr(target, "name", "") or "Track")[:32]
        if getattr(song.view, "selected_track", None) == target:
            self.pages.locked_device = None
            self.pages.rack_stack = []
        try:
            with undo_step(song):
                song.delete_track(tracks.index(target))
        except (AttributeError, RuntimeError, TypeError, ValueError):
            result.message = "Couldn't delete " + name
            return False
        result.message = "Deleted %s · Undo brings it back" % name
        return True

    def _duplicate_track_index(self, song, result, index):
        """DUPLICATE + GROUP A–H: duplicate that track of the current 8-track bank."""
        visible = self._visible_tracks(song)
        pos = self.track_offset + index
        if not (0 <= pos < len(visible)):
            return False
        target = visible[pos]
        tracks = list(getattr(song, "tracks", ()) or ())
        dup = getattr(song, "duplicate_track", None)
        if target not in tracks or not callable(dup):
            return False
        name = str(getattr(target, "name", "") or "Track")[:28]
        try:
            with undo_step(song):
                dup(tracks.index(target))
        except LIVE_ERRORS:
            result.message = "Couldn't duplicate " + name
            return False
        result.message = "Duplicated " + name
        return True

    def _new_audio_track(self, song, result):
        creator = getattr(song, "create_audio_track", None)
        if not callable(creator):
            result.message = "Live can't create an audio track here"
            return False
        created = None
        try:
            with undo_step(song):
                created = creator(-1)
                if created is None:
                    after = list(getattr(song, "tracks", ()) or ())
                    created = after[-1] if after else None
                if created is not None:
                    song.view.selected_track = created
        except LIVE_ERRORS:
            result.message = "Live couldn't create an audio track"
            return False
        visible = self._visible_tracks(song)
        if created is not None and created in visible:
            self.track_offset = visible.index(created) // 8 * 8
        slot = group_slot(visible.index(created)) if created is not None and created in visible else "end"
        result.message = "New audio track · %s · %s" % (slot, str(getattr(created, "name", "") or "Audio")[:24])
        return True

    def _song_clock(self, song):
        """Anchor Live's beat position to the monotonic clock; re-anchored when transport or tempo changes."""
        playing = bool(song.is_playing)
        tempo = float(song.tempo)
        key = (playing, tempo)
        if getattr(self, "_clock_key", None) != key:
            self._clock_key = key
            self._clock = dict(ns=time.monotonic_ns(), beat=float(getattr(song, "current_song_time", 0.0) or 0.0),
                               tempo=tempo, running=playing)
        return self._clock

    def _track_strip_snapshot(self, song):
        tracks = self._visible_tracks(song)
        if not tracks:
            return []
        self.track_offset = min(self.track_offset, max(0, len(tracks) - 1) // 8 * 8)
        selected = song.view.selected_track
        out = []
        for t in tracks[self.track_offset:self.track_offset + 8]:
            out.append(dict(
                name=str(getattr(t, "name", "") or "")[:24],
                color=int(getattr(t, "color", 0) or 0),
                selected=t == selected,
                mute=bool(getattr(t, "mute", False)),
                solo=bool(getattr(t, "solo", False)),
                arm=bool(getattr(t, "arm", False)),
                canArm=bool(getattr(t, "can_be_armed", False)),
                isMidi=bool(getattr(t, "has_midi_input", False)),
            ))
        return out

    def _remember_pad_mode(self, track, mode):
        if track is None or mode not in PAD_PAGES:
            return
        updated = []
        for other, saved in self.track_pad_modes:
            try:
                if other == track:
                    continue
                updated.append((other, saved))
            except (RuntimeError, TypeError):
                continue
        if len(updated) >= 64:
            updated.pop(0)
        updated.append((track, mode))
        self.track_pad_modes = updated

    def _preferred_pad_mode(self, track):
        if track is None or not getattr(track, "has_midi_input", False):
            return None
        for other, saved in reversed(self.track_pad_modes):
            try:
                if other == track and saved in PAD_PAGES:
                    return saved
            except (RuntimeError, TypeError):
                continue
        devices_list = list(getattr(track, "devices", ()) or ())
        if visible_rack(devices_list) is not None:
            return "Drum"
        if devices_list:
            return "Keys"
        return None

    def _switch_pad_mode_for_track(self, target):
        if self.pages.pad_mode not in PAD_PAGES:
            return
        desired = self._preferred_pad_mode(target)
        if desired is None or desired == self.pages.pad_mode:
            return
        self.pages.pad_mode = desired
        if self.pages.mode in PAD_PAGES and self.pages.mode != desired:
            self.pages.close()
            self.pages.mode = desired
            self.pages.generation += 1

    def _show_device_chain_if_other_clip(self, song, target):
        """Switch Live's Detail panel off another track's clip so track selection & browser loads target `target`."""
        if self.application is None:
            return
        try:
            detail = getattr(song.view, "detail_clip", None)
            owner = getattr(detail, "canonical_parent", None)
            if owner is not None and not hasattr(owner, "devices"):
                owner = getattr(owner, "canonical_parent", None)
            if detail is None or owner != target:
                app_view = getattr(self.application(), "view", None)
                show = getattr(app_view, "show_view", None)
                if callable(show):
                    show("Detail/DeviceChain")
        except (AttributeError, RuntimeError, TypeError):
            pass

    def _select_track_index(self, song, index, auto_arm=False):
        tracks = self._visible_tracks(song)
        pos = self.track_offset + index
        if not (0 <= pos < len(tracks)):
            return False
        previous = getattr(song.view, "selected_track", None)
        self._remember_pad_mode(previous, self.pages.pad_mode)
        target = tracks[pos]
        song.view.selected_track = target
        try:
            scenes = list(getattr(song, "scenes", ()) or ())
            scene = getattr(song.view, "selected_scene", None)
            slots = getattr(target, "clip_slots", ()) or ()
            if scene in scenes:
                scene_idx = scenes.index(scene)
                if scene_idx < len(slots):
                    song.view.highlighted_clip_slot = slots[scene_idx]
        except LIVE_ERRORS:
            pass
        self._show_device_chain_if_other_clip(song, target)
        if auto_arm and getattr(target, "can_be_armed", False) and getattr(target, "has_midi_input", False):
            try:
                arm_performance(song, target, selecting=True)
            except LIVE_ERRORS:
                pass
        self._switch_pad_mode_for_track(target)
        return True

    def _toggle_track_flag(self, song, field, index=None):
        tracks = self._visible_tracks(song)
        if index is not None:
            pos = self.track_offset + index
            if not (0 <= pos < len(tracks)):
                return False
            target = tracks[pos]
        else:
            target = song.view.selected_track
        if target == getattr(song, "master_track", None):
            return False
        if field == "arm" and not getattr(target, "can_be_armed", False):
            return False
        try:
            setattr(target, field, not bool(getattr(target, field, False)))
            return True
        except (AttributeError, RuntimeError, TypeError):
            return False

    def _performance_slot(self, song, route=None):
        """The armed MK3 track and its slot in the selected scene, or (None, None)."""
        try:
            target, _ = route or performance_route(song)
            slot = scene_slot(song, target) if target is not None and not target.is_frozen else None
            return (target, slot) if slot is not None else (None, None)
        except LIVE_ERRORS:
            return None, None

    def _arranger(self):
        """True while Live shows Arrangement View: REC, PATTERN, EVENTS and DUPLICATE then work on the timeline."""
        if self.application is None:
            return False
        try:
            return bool(self.application().view.is_view_visible("Arranger"))
        except (AttributeError, RuntimeError, TypeError):
            return False

    def _sync_workspace(self, song):
        """Keep shared pages in place. Swap only grids specific to the other view."""
        pages = self.pages
        arranger = self._arranger()
        if pages.arranger == arranger:
            return
        pages.arranger = arranger
        self.listeners.structure()
        if pages.mode in ("Arrange", "Session"):
            timeline = pages.mode == "Arrange" or pages.song_pads.kind == "Sections"
            if timeline != arranger:
                pages.apply(dict(action="page.mode", mode="Arrange" if arranger else "Session"), song)
        elif pages.mode in ("Step", "Browser") or pages.studio.kind in ("Events", "Automation", "Sampling"):
            # Reject input sent against the old clip before the next snapshot.
            pages.generation += 1
        if not arranger:
            pages.studio.stop_pass()

    def _route_track(self, song):
        try:
            return performance_route(song)[0]
        except LIVE_ERRORS:
            return None

    def _edit_clip(self, song):
        """The clip EVENTS and DUPLICATE act on: the selected slot's clip, else the take where the pads play."""
        target = self.pages.route_track
        if getattr(target, "is_frozen", False):
            target = None
        return resolve_edit_clip(song, False, target, allow_detail=False)

    def _record(self, song, result):
        """REC on every page. Records where the pads play: the armed MK3 track's slot in the selected scene.

        Without an MK3 track, REC records on the selected track as before, which also covers armed
        audio tracks.
        """
        if self._arranger():
            ok, result.message = arrangement.record(song, self.looper.overdub)
            self.next_take = time.monotonic()
            return ok
        target, slot = self._performance_slot(song)
        if slot is not None:
            ok, result.message = self.looper.record(song, slot, target)
            self.next_take = time.monotonic()  # Poll the take until it finishes.
            return ok
        return self._smart_record(song)

    def _smart_record(self, song):
        # Toggle session_record when available; also start recording on an empty armed highlighted slot if stopped.
        slot = getattr(song.view, "highlighted_clip_slot", None)
        track = song.view.selected_track
        if (slot is not None and not getattr(slot, "has_clip", True) and
                getattr(track, "arm", False) and not getattr(track, "is_frozen", False)):
            try:
                slot.fire()
                return True
            except (AttributeError, RuntimeError, TypeError):
                pass
        if hasattr(song, "session_record"):
            song.session_record = not bool(song.session_record)
            return True
        return False

    def _take(self, song, now, route):
        try:
            if getattr(song, "is_counting_in", False):
                if self.listeners.count_in_ns is None:
                    self.listeners.count_in_ns = time.monotonic_ns()
                take = arrangement.take(song)
                # Only an Arrangement take has a meaningful song position for the "Recording" cue.
                take.update(anchorNs=self.listeners.count_in_ns, numerator=int(song.signature_numerator),
                            arranger=bool(self._arranger()))
            elif self._arranger():
                take = arrangement.take(song)
            else:
                _, slot = self._performance_slot(song, route)
                take = self.looper.take(slot, bar_length(song))
        except (AttributeError, RuntimeError, TypeError, ValueError):
            take = None
        if not take or take["state"] != "count-in":
            self.listeners.count_in_ns = None
        # Polled during count-in too, in case Live's is_counting_in listener doesn't fire when it ends.
        self.next_take = now + 0.15 if take else 0.0
        return take

    def _sound(self, song):
        if self.pages.mode not in PAD_PAGES:
            return None
        try:
            return self.pages.sound.snapshot(song, self.pages.mode, self.pages.format_value, self.drum_controls.reference)
        except LIVE_ERRORS:
            return None

    def _log_page_error(self, error):
        """Log why a page fell back to "<Mode> unavailable" (once per distinct error) so it can be traced in Log.txt."""
        log = getattr(self.pages.places, "log", None)
        text = "%s: %s" % (type(error).__name__, error)
        if not callable(log) or text == getattr(self, "last_page_error", None):
            return
        self.last_page_error = text
        import traceback
        log("MK3Live %s page unavailable: %s" % (self.pages.mode, "".join(traceback.format_exception(type(error), error, error.__traceback__))[-1500:]))

    def _log_command_error(self, action, error):
        """Log an unexpected exception inside apply() (once per distinct action/error) so failures leave a trace."""
        log = getattr(self.pages.places, "log", None)
        key = (action, type(error).__name__, str(error))
        if not callable(log) or key == getattr(self, "last_command_error", None):
            return
        self.last_command_error = key
        import traceback
        log("MK3Live command %r failed: %s" % (action, "".join(traceback.format_exception(type(error), error, error.__traceback__))[-1500:]))

    def _pigments(self, song, refresh):
        if self.pages.mode not in PAD_PAGES and self.pages.mode != "Device":
            return None
        try:
            return self.pages.pigments.snapshot(song, self.pages, self.drum_controls.reference, refresh)
        except LIVE_ERRORS:
            return None

    def _synth(self, song, refresh):
        """The `synth*` state fields: the native synth in focus, its watched values, choices, matrix, reads and loads."""
        fields = dict(synth=None, synthValues=None, synthOptions=None, synthMatrix=None,
                      synthRead=self.pages.synth.read_state, synthLoad=self.pages.synth.load_state)
        if self.pages.mode not in PAD_PAGES and self.pages.mode != "Device":
            return fields
        control, reference = self.pages.synth, self.drum_controls.reference
        try:
            fields["synth"] = control.snapshot(song, self.pages, reference, refresh)
            if fields["synth"] is not None:
                fields["synthValues"] = control.values(song, self.pages, reference)
                fields["synthOptions"] = control.options(song, self.pages, reference)
                fields["synthMatrix"] = control.matrix(song, self.pages, reference, refresh)
        except LIVE_ERRORS:
            fields["synth"] = None
        return fields

    def offers_playable(self, mode):
        """Keys and Chords swap D8 (Device) for Make playable while no track receives the pads."""
        return mode in ("Keys", "Chords") and self.route_broken and self.can_make_playable

    def _new_track(self, song, result):
        ok, result.message = create_playable_midi_track(song)
        visible = self._visible_tracks(song)
        if ok and song.view.selected_track in visible:
            self.track_offset = visible.index(song.view.selected_track) // 8 * 8
        return ok

    @property
    def message(self):
        return self.last_result.message

    @property
    def retry(self):
        return self.last_result.retry

    def apply(self, cmd, song):
        return self.execute(cmd, song).ok

    def execute(self, cmd, song):
        result = CommandResult()
        result.ok = self._dispatch(cmd, song, result)
        self.last_result = result
        return result

    def _dispatch(self, cmd, song, result):
        action = cmd.get("action")
        if action in ("page.nudge", "sound.nudge") and cmd.get("punch") is True:
            if not song.is_playing or not (song.record_mode or getattr(song, "session_record", False)):
                result.message = "Start recording before AUTO + turn"
                return False
            if not song.session_automation_record:
                song.session_automation_record = True
                self.auto_punch = (song, time.monotonic() + 0.9)
                ok = False
                try:
                    ok = self._apply(cmd, song, result)
                    return ok
                finally:
                    if not ok:
                        self.end_auto_punch()
        return self._apply(cmd, song, result)

    def _apply(self, cmd, song, result):
        action = cmd.get("action")
        self._sync_workspace(song)
        self.pages.route_track = self._route_track(song)
        self.pages.group_offset = self.track_offset
        if not isinstance(action, str):
            return False
        domain = action.partition(".")[0]
        if action in ("clip.grid", "clip.triplet", "clip.strength", "clip.record_quantize"):
            domain = "loop"
        handler = self._commands.get(domain)
        return handler(self, action, cmd, song, result) if handler else False

    def _page_command(self, action, cmd, song, result):
        if action == "page.soft" and cmd.get("index") == 6 and self.pages.mode == "Mixer":
            return self._new_audio_track(song, result)
        if action == "page.soft" and cmd.get("index") == 7 and self.pages.mode == "Mixer":
            ok = self._new_track(song, result)
            if ok:
                self._remember_pad_mode(song.view.selected_track, "Keys")
                self.pages.pad_mode = "Keys"
            return ok
        if action == "page.soft" and cmd.get("index") == 7 and self.offers_playable(self.pages.mode):
            ok, result.message = make_playable(song)
            return ok
        if isinstance(action, str) and action.startswith("page."):
            if action == "page.mode" and cmd.get("mode") in ("Arrange", "Session") and self.application:
                timeline = cmd["mode"] == "Arrange" or cmd.get("workspace") == "Sections"
                if timeline != self.pages.arranger:
                    self.application().view.show_view("Arranger" if timeline else "Session")
                    if self._arranger() != timeline:
                        result.message = "Could not switch Live view"
                        return False
                    self.pages.arranger = timeline
            elif action == "page.mode" and cmd.get("mode") == "Browser":
                self._show_device_chain_if_other_clip(song, song.view.selected_track)
            self.pages.notice = None
            ok = self.pages.apply(cmd, song)
            if self.pages.notice:
                result.message, self.pages.notice = self.pages.notice, None
            if self.pages.mode == "Browser" and (action == "page.soft" and cmd.get("index") == 7 or action == "page.push"):
                if self.pages.places.status:
                    result.message = self.pages.places.status
            if ok and action in ("page.mode", "page.padMode"):
                self._remember_pad_mode(self._route_track(song) or song.view.selected_track, self.pages.pad_mode)
            return ok
        return False

    def _transport_command(self, action, cmd, song, result):
        if action == "transport.auto_end":
            self.end_auto_punch()
            return True
        if action == "transport.auto_held":
            if self.auto_punch:
                self.auto_punch = (song, time.monotonic() + 0.9)
            return True
        if action == "transport.play":
            if not song.is_playing and not getattr(song, "is_counting_in", False):
                # start_playing() jumps to Live's insert marker, which can be far from the playhead.
                song.continue_playing()
            return True
        if action == "transport.stop":
            if song.is_playing or getattr(song, "is_counting_in", False):
                track = self._route_track(song) or song.view.selected_track
                # Stopping during the count-in recorded nothing: leave the selection alone.
                finishing = (self._arranger() and getattr(song, "record_mode", False)
                             and not getattr(song, "is_counting_in", False))
                # Read the take's end first: stopping can return the playhead to the insert marker.
                end = float(song.current_song_time) if finishing else 0.
                song.stop_playing()
                if finishing:
                    clips = list(getattr(track, "arrangement_clips", ()))
                    take = next((c for c in reversed(clips) if float(c.start_time) < end <= float(c.end_time) + 0.01), None)
                    # Stopped right on a loop wrap: the playhead sits at the take's start.
                    take = take or next((c for c in reversed(clips) if abs(float(c.start_time) - end) < 0.01), None)
                    if take is not None:
                        try:
                            song.view.detail_clip = take
                        except LIVE_ERRORS:
                            pass
            elif hasattr(song, "current_song_time"):
                cur = float(getattr(song, "current_song_time", 0.0) or 0.0)
                loop_start = float(getattr(song, "loop_start", 0.0) or 0.0)
                if getattr(song, "loop", False) and abs(cur - loop_start) > 0.01:
                    song.current_song_time = loop_start
                    result.message = "Rewound to loop start · bar %d" % arrangement.bar_of(song, loop_start)
                elif cur > 0.01:
                    song.current_song_time = 0.0
                    result.message = "Rewound to bar 1"
            return True
        if action == "transport.perform":
            if self.pages.mode != "Session" or self.pages.song_pads.kind == "Sections":
                return False
            # Like Live's own button: PLAY starts the take.
            song.record_mode = not song.record_mode
            result.message = "Arrangement recording on" if song.record_mode else "Arrangement recording off"
            return True
        if action == "transport.record":
            return self._record(song, result)
        if action == "transport.retry_take":
            ok, result.message = arrangement.retry_take(song, self.looper.overdub)
            self.next_take = time.monotonic()
            return ok
        if action == "transport.capture":
            fn = getattr(song, "capture_midi", None)
            if getattr(song, "can_capture_midi", True) is False:
                result.message = "Nothing to capture yet. Play something first."
                return False
            if callable(fn):
                fn()
                result.message = "Captured MIDI"
                return True
            return False
        if action == "transport.restart":
            # Jump to the start (or the loop start) and play, like Maschine's RESTART.
            if hasattr(song, "current_song_time"):
                song.current_song_time = float(getattr(song, "loop_start", 0.0) if getattr(song, "loop", False) else 0.0)
                if not song.is_playing:
                    song.continue_playing()
                return True
            return False
        if action == "transport.loop":
            if hasattr(song, "loop"):
                song.loop = not bool(song.loop)
                return True
            return False
        if action == "transport.metronome":
            if hasattr(song, "metronome"):
                song.metronome = not bool(song.metronome)
                return True
            return False
        if action == "transport.auto_arm":
            if self._arranger() and getattr(song, "re_enable_automation_enabled", False):
                fn = getattr(song, "re_enable_automation", None)
                if callable(fn):
                    fn()
                    result.message = "Automation re-enabled"
                    return True
            if hasattr(song, "session_automation_record"):
                song.session_automation_record = not bool(song.session_automation_record)
                return True
            return False
        if action == "transport.tempo_nudge":
            delta = cmd.get("delta", 0)
            if type(delta) is not int or abs(delta) > 256:
                return False
            step = 0.1 if cmd.get("fine") is True else 1.0
            song.tempo = max(20.0, min(999.0, round(float(song.tempo) + delta * step, 2)))
            return True
        if action == "transport.swing_nudge":
            delta = cmd.get("delta", 0)
            if type(delta) is not int or abs(delta) > 256 or not hasattr(song, "swing_amount"):
                return False
            song.swing_amount = max(0.0, min(1.0, float(song.swing_amount) + delta / 100.0))
            return True
        if action == "transport.tap":
            song.tap_tempo()
            return True
        return False

    def _loop_command(self, action, cmd, song, result):
        if action in ("loop.length", "loop.overdub", "clip.grid", "clip.triplet", "clip.strength", "clip.record_quantize"):
            ok, result.message = self.looper.apply_setting(cmd, song)
            if ok and action == "loop.length" and self._arranger():
                ok, result.message = arrangement.length(song, self.looper.bars)
                if ok:
                    self.pages.arrange.reveal_range(song, song.loop_start, song.loop_length)
            return ok
        if action == "loop.to_start":
            ok, result.message = arrangement.to_bar_one(song, self.looper.bars)
            if ok:
                self.pages.arrange.reveal_range(song, song.loop_start, song.loop_length)
            return ok
        if action == "loop.at_playhead":
            ok, result.message = arrangement.at_playhead(song, self.looper.bars)
            if ok:
                self.pages.arrange.reveal_range(song, song.loop_start, song.loop_length)
            return ok
        if action == "loop.toggle":
            ok, result.message = arrangement.toggle_loop(song)
            return ok
        if action == "loop.punch":
            ok, result.message = arrangement.toggle_punch(song)
            return ok
        if action == "loop.fit_clip":
            clip = (arrangement.timeline_target(song) if self.pages.mode == "Arrange" else
                    arrangement.edit_clip(song, self._route_track(song)))
            ok, result.message = arrangement.fit_loop_to_clip(song, clip)
            if ok:
                self.pages.arrange.reveal_range(song, song.loop_start, song.loop_length)
            return ok
        if action in ("loop.shift", "loop.move", "loop.start", "loop.end", "loop.playhead"):
            delta = cmd.get("delta", 0)
            if type(delta) is not int or abs(delta) > 256:
                return False
            fine = cmd.get("fine") is True
            if action == "loop.shift":
                ok, result.message = arrangement.shift_section(song, delta, self.looper.bars)
            elif action == "loop.move":
                ok, result.message = arrangement.move_brace(song, delta, fine)
            elif action == "loop.start":
                ok, result.message = arrangement.move_start(song, delta, fine)
            elif action == "loop.end":
                ok, result.message = arrangement.move_end(song, delta, fine)
            else:
                ok, result.message = arrangement.scrub_playhead(song, delta, fine)
            if ok:
                if action == "loop.playhead":
                    self.pages.arrange.reveal_range(song, song.current_song_time)
                else:
                    self.pages.arrange.reveal_range(song, song.loop_start, song.loop_length)
            return ok
        if action == "arrange.cue_set":
            ok, result.message = arrangement.set_cue(song)
            return ok
        if action == "arrange.cue_jump":
            delta = cmd.get("delta", 1)
            if type(delta) is not int or not delta:
                return False
            ok, result.message = arrangement.jump_cue(song, delta)
            if ok:
                self.pages.arrange.reveal_range(song, song.current_song_time)
            return ok
        if action == "arrange.stamp_scene":
            scene_index = cmd.get("sceneIndex")
            if scene_index is not None and type(scene_index) is not int:
                return False
            ok, result.message = arrangement.stamp_scene(song, scene_index=scene_index)
            if ok:
                self.pages.arrange.reveal_range(song, song.loop_start, song.loop_length)
            return ok
        return False

    def _select_probe_track(self, song, cmd, index):
        tracks = self._visible_tracks(song)
        if (self.track_offset or index not in (0, 1) or cmd.get("autoArm") or
                any(getattr(t, "can_be_armed", False) and t.arm for t in tracks[:8]) or
                [t.name for t in tracks[:8]] != ["MK3 Probe %d" % i for i in range(8)]):
            return False
        if cmd.get("listenerOnly"):
            # Reproduce a selection originating in Live. Do not request a
            # refresh here. The normal selected_track listener must do it.
            song.view.selected_track = tracks[index]
            return True
        return self._select_track_index(song, index)

    def _track_command(self, action, cmd, song, result):
        if action == "track.make_playable":
            ok, result.message = make_playable(song)
            return ok
        if action == "track.new_midi":
            ok = self._new_track(song, result)
            if ok:
                self._remember_pad_mode(song.view.selected_track, "Keys")
                self.pages.pad_mode = "Keys"
                if self.pages.mode == "Drum":
                    self.pages.close()
                    self.pages.mode = "Keys"
                    self.pages.generation += 1
            return ok
        if action == "track.select":
            index = cmd.get("index")
            if type(index) is not int:
                return False
            if cmd.get("benchmark"):
                return self._select_probe_track(song, cmd, index)
            return self._select_track_index(song, index, auto_arm=cmd.get("autoArm") is True)
        if action == "track.bank":
            delta = cmd.get("delta", 0)
            if type(delta) is not int:
                return False
            self.track_offset = max(0, self.track_offset + 8 * delta)
            return True
        if action == "track.move_prepare":
            from .track_move import prepare
            self.pending_move = None
            token = cmd.get("token")
            if (self.pages.mode != "Arrange" or not self._arranger() or not isinstance(token, str)
                    or cmd.get("generation") != self.pages.generation
                    or not same(song.view.selected_track, self.pages.arrange.displayed_track)):
                result.message = "Refresh the Arrangement selection"
                return False
            try:
                expected = prepare(song, cmd.get("index"), cmd.get("delta"))
            except LIVE_ERRORS as error:
                result.message = str(error) or "Track selection unavailable"
                return False
            self.pending_move = (token, time.monotonic() + 1.5, expected)
            return True
        if action == "track.move_verify":
            from .track_move import verified
            move, self.pending_move = self.pending_move, None
            if not move or move[0] != cmd.get("token") or time.monotonic() > move[1] or not verified(song, move[2]):
                result.message = "Move unconfirmed · check Live"
                return False
            self.track_offset = move[2].index(song.view.selected_track) // 8 * 8
            self.listeners.structure()
            result.message = "Moved " + str(song.view.selected_track.name)[:32]
            return True
        if action == "track.delete":
            index = cmd.get("index")
            return type(index) is int and self._delete_track_index(song, result, index)
        if action == "track.delete_selected":
            return self._delete_track(song, result, getattr(song.view, "selected_track", None))
        if action == "track.duplicate":
            index = cmd.get("index")
            return type(index) is int and self._duplicate_track_index(song, result, index)
        if action == "track.new_audio":
            return self._new_audio_track(song, result)
        if action in ("track.mute", "track.solo", "track.arm"):
            index = cmd.get("index")
            if index is not None and type(index) is not int:
                return False
            return self._toggle_track_flag(song, action.split(".")[1], index)
        return False

    def _clip_command(self, action, cmd, song, result):
        if action in ("clip.mute", "clip.move"):
            if not self.pages.arranger:
                result.message = "Switch Live to Arrangement View to edit clips"
                return False
            if self.pages.mode != "Arrange" or self.pages.generation != cmd.get("generation"):
                return False
            clip = arrangement.timeline_target(song)
            named = (cmd.get("start"), cmd.get("end"))
            # The host names the clip it showed as the target; refuse if the target has moved on since,
            # unless it names the range of a clip it just moved and hasn't seen the new state for yet.
            recent = self.moved_from is not None and self.moved_from[0] == named and same(self.moved_from[1], clip)
            if clip is None or not (arrangement.matches(clip, *named) or recent):
                result.message = "Select an Arrangement clip"
                return False
            if getattr(clip, "is_recording", False):
                result.message = "Finish recording before editing the clip"
                return False
            if action == "clip.mute":
                try:
                    clip.muted = not clip.muted
                except LIVE_ERRORS:
                    result.message = "Live couldn't switch this clip"
                    return False
                result.message = ("Off · " if clip.muted else "On · ") + arrangement.target_label(song, clip)
                return True
            delta = cmd.get("delta")
            if type(delta) is not int or not 0 < abs(delta) <= 1024:
                return False
            ok, result.message = arrangement.move_clip(song, clip, delta)
            moved = getattr(song.view, "detail_clip", None) if ok else None
            self.moved_from = (named, moved) if moved is not None else None
            if moved is not None:
                self.pages.arrange.show(song, moved)
            return ok
        if action == "clip.duplicate" and self._arranger():
            if cmd.get("section") is True:
                ok, result.message = arrangement.duplicate_section(song)
                if ok:
                    self.pages.arrange.reveal_range(song, song.loop_start, song.loop_length)
                return ok
            clip = (arrangement.timeline_target(song) if self.pages.mode == "Arrange" else
                    arrangement.edit_clip(song, self._route_track(song)))
            if getattr(clip, "is_arrangement_clip", False):
                ok, result.message = arrangement.duplicate(song, clip)
                return ok
            result.message = "Select an Arrangement clip to duplicate"
            return False
        if action == "clip.delete":
            if self._arranger():
                ok, result.message = arrangement.delete_clip(song, self._route_track(song), self.pages.mode == "Arrange")
                return ok
            slot, clip = self._edit_clip(song)
            if slot is not None and clip is not None and hasattr(slot, "delete_clip"):
                title = clip_name(clip)
                slot.delete_clip()
                result.message = "Deleted " + title
                return True
            result.message = "Select a clip to delete"
            return False
        if action == "clip.duplicate":
            slot, clip = self._edit_clip(song)
            if clip is not None:
                if getattr(clip, "is_midi_clip", False) and hasattr(clip, "duplicate_loop"):
                    clip.duplicate_loop()
                    length = float(getattr(clip, "length", 0) or 0)
                    result.message = "Doubled " + clip_name(clip) + (
                        " to %g bars" % round(length / bar_length(song), 2) if length else "")
                    return True
                track = getattr(slot, "canonical_parent", None) or song.view.selected_track
                if hasattr(track, "duplicate_clip_slot") and slot in list(track.clip_slots):
                    track.duplicate_clip_slot(list(track.clip_slots).index(slot))
                    result.message = "Duplicated " + clip_name(clip)
                    return True
            return False
        if action in ClipOps.actions:
            ok, result.message = self.clip_ops.apply(cmd, song, self.pages, self.drum_controls, self.looper)
            return ok
        if action == "clip.quantize":
            _, clip = resolve_edit_clip(song, self.pages.arranger, self.pages.route_track, mode=self.pages.mode)
            with undo_step(song, enabled=getattr(clip, "is_midi_clip", False)):
                ok, result.message = self.looper.quantize(clip, cmd.get("amount"))
            return ok
        if action == "clip.create" and self._arranger():
            target = (song.view.selected_track if self.pages.mode == "Arrange"
                      else (self._route_track(song) or song.view.selected_track))
            ok, result.message = arrangement.create_clip(song, target, bars=self.looper.bars)
            if ok:
                created = getattr(song.view, "detail_clip", None)
                if created is not None and getattr(created, "is_arrangement_clip", False):
                    self.pages.arrange.reveal_range(song, created.start_time, created.end_time - created.start_time)
            return ok
        if action == "clip.create":
            slot = getattr(song.view, "highlighted_clip_slot", None)
            track = song.view.selected_track
            if (slot is not None and not getattr(slot, "has_clip", True) and
                    getattr(track, "has_midi_input", False) and not getattr(track, "is_frozen", False)):
                bars = max(1, min(16, int(cmd.get("bars") or self.looper.bars or 2)))
                slot.create_clip(bars * bar_length(song))
                result.message = "New %d-bar clip" % bars
                return True
            return False
        return False

    def _view_command(self, action, cmd, song, result):
        if action == "view.back_to_arranger":
            if hasattr(song, "back_to_arranger"):
                song.back_to_arranger = False
                result.message = "Back to Arrangement"
                return True
            return False
        if action == "view.toggle_arranger":
            if self.application is None:
                return False
            view = self.application().view
            showing_arranger = bool(view.is_view_visible("Arranger"))
            view.show_view("Session" if showing_arranger else "Arranger")
            self._sync_workspace(song)
            return self.pages.arranger != showing_arranger
        if action == "view.follow":
            view = getattr(song, "view", None)
            if view is None or not hasattr(view, "follow_song"):
                return False
            view.follow_song = not bool(view.follow_song)
            return True
        return False

    def _device_command(self, action, cmd, song, result):
        if action == "device.lock":
            return self.pages.toggle_device_lock(song)
        if action in ("device.toggle", "device.delete", "rack.variation", "rack.randomize"):
            device = self.pages.device(song)
            if action == "device.toggle":
                ok, result.message = devices.toggle(device)
            elif action == "device.delete":
                ok, result.message = devices.delete(song, device)
                if ok:
                    self.pages.locked_device = None
            elif action == "rack.variation":
                ok, result.message = devices.variation(devices.rack_for(song, device), cmd.get("store") is True)
            else:
                ok, result.message = devices.randomize(devices.rack_for(song, device))
            return ok
        if isinstance(action, str) and action.startswith("synth."):
            ok, result.message = self.pages.synth.apply(cmd, song, self.pages, self.drum_controls.reference)
            return ok
        if isinstance(action, str) and action.startswith("pigments."):
            ok, result.message = self.pages.pigments.apply(cmd, song, self.pages, self.drum_controls.reference)
            result.retry = not ok and result.message == NOT_INDEXED
            return ok
        if action == "browser.load_file":
            parts = cmd.get("parts")
            if not isinstance(parts, list) or not all(isinstance(p, str) for p in parts):
                return False
            places = self.pages.places
            target_track = cmd.get("targetTrack")
            if target_track is not None and not isinstance(target_track, str):
                target_track = None
            replace_id = cmd.get("replaceId") if isinstance(cmd.get("replaceId"), str) else None
            rack_name = cmd.get("rackName") if isinstance(cmd.get("rackName"), str) else None
            ok = places.load_user_library_path(parts, song, target_track=target_track, replace_id=replace_id,
                                               prefer=self.pages.device(song), rack_name=rack_name)
            if ok:
                result.message = places.status or None
            else:
                result.message = places.status or "Couldn't load the preset"
                result.retry = places.status == NOT_INDEXED
            return ok
        return False

    def _performance_command(self, action, cmd, song, result):
        if isinstance(action, str) and action.startswith("sound."):
            if self.pages.mode not in PAD_PAGES:
                return False
            return self.pages.sound.apply(cmd, song, self.pages.mode, self.drum_controls.reference)
        if action == "perform.set":
            norm = cmd.get("value")
            if not isinstance(norm, (int, float)):
                return False
            # The Perform strip plays the knob you touched last, else the device's first control.
            param = self.pages.touched_param()
            if param is None:
                params = self.pages.device_parameters(self.pages.device(song))
                param = next((p for p in params if p is not None and getattr(p, "is_enabled", True)), None)
            if param is None:
                return False
            clamped = max(0.0, min(1.0, float(norm)))
            param.value = param.min + clamped * (param.max - param.min)
            return True
        if isinstance(action, str) and action.startswith("drum."):
            return self.drum_controls.apply(cmd, song, arranger=self._arranger(), mode=self.pages.mode)
        return False

    def _edit_command(self, action, cmd, song, result):
        if action == "edit.drums":
            matches = [t for t in song.tracks if t.name == cmd.get("track")]
            if len(matches) != 1:
                return False
            song.view.selected_track = matches[0]
            return self.pages.apply({"action": "page.mode", "mode": "Drum"}, song)
        if action in ("edit.undo", "edit.step_undo"):
            if song.can_undo:
                song.undo()
                result.message = "Step undo" if action == "edit.step_undo" else "Undo"
            else:
                result.message = "Nothing to undo"
            return True
        if action in ("edit.redo", "edit.step_redo"):
            if song.can_redo:
                song.redo()
                result.message = "Step redo" if action == "edit.step_redo" else "Redo"
            else:
                result.message = "Nothing to redo"
            return True
        return False

    def _volume_command(self, action, cmd, song, result):
        if cmd.get("target") != "volume" or cmd.get("generation") != self.generation or self.track is None:
            return False
        if action not in ("gesture.begin", "gesture.held", "gesture.end", "parameter.nudge"):
            return False
        if action == "gesture.begin" and not isinstance(cmd.get("gesture"), str):
            return False
        return self.volume.adjust(cmd, 0, self.track.mixer_device.volume, cmd.get("delta"), immediate=True)

    _commands = {
        "page": _page_command, "transport": _transport_command, "loop": _loop_command,
        "arrange": _loop_command, "view": _view_command, "track": _track_command,
        "clip": _clip_command, "edit": _edit_command, "device": _device_command,
        "rack": _device_command, "synth": _device_command, "pigments": _device_command,
        "browser": _device_command, "drum": _performance_command, "sound": _performance_command,
        "perform": _performance_command, "gesture": _volume_command, "parameter": _volume_command,
    }

    def tick(self, session, song):
        if session is None or session.closed.is_set():
            if self.session is not None:
                self.disconnect()
            return
        if session is not self.session:
            self.disconnect()
            self.session = session
            self.last_id = 0
            self.previous = None
            self.last_meter = None
            self.revision = 0
            self.next_state = 0
            self.reconcile_at = 0
        if self.auto_punch and (not song.is_playing or time.monotonic() >= self.auto_punch[1]
                                or not (song.record_mode or getattr(song, "session_record", False))):
            self.end_auto_punch()
        if self.pending_move and time.monotonic() > self.pending_move[1]:
            self.pending_move = None
        if self.pages.studio.automation_pass and not self._arranger():
            self.pages.studio.stop_pass()
        self.pages.studio.tick(song)
        self.pages.expire()
        if self.listeners.rebind:
            self.pages.bank_cache = None  # A device or its parameter list changed.
            self.pages.sound.bank_cache = None
            self.pages.pigments.invalidate()
            self.pages.synth.invalidate()
        self.volume.expire()
        deadline = time.monotonic() + 0.002
        changed = mode_reply = False
        for _ in range(32):
            if time.monotonic() >= deadline or session.closed.is_set():
                break
            try:
                arrived_ns, cmd = session.commands.get_nowait()
            except queue.Empty:
                break
            self.queue_wait_ms.append((time.monotonic_ns() - arrived_ns) / 1e6)
            cid = cmd.get("id")
            if type(cid) is not int or cid < 1:
                session.close()
                return
            if cid in self.results:
                session.reply("result", id=cid, **self.results[cid])
                continue
            if cid != self.last_id + 1:
                session.close()
                return
            applied_start = time.monotonic_ns()
            try:
                self.bind(song.view.selected_track)
                result = self.execute(cmd, song)
            except Exception as err:
                self._log_command_error(cmd.get("action"), err)
                self.last_result = result = CommandResult()
            ok = result.ok
            fields = result.fields(cmd.get("action"))
            self.results[cid] = fields
            self.last_id = cid
            if len(self.results) > 128:
                self.results.popitem(last=False)
            session.reply("result", id=cid, arrivedNs=arrived_ns, applyNs=applied_start,
                          finishNs=time.monotonic_ns(), depth=session.commands.qsize(), **fields)
            act = str(cmd.get("action"))
            if act == "track.select" and ok and cmd.get("benchmark") and cmd.get("listenerOnly"):
                continue
            if act not in ("page.held", "gesture.held", "sound.held", "transport.auto_held"):
                changed = True
                if act == "page.mode" and ok:
                    mode_reply = True
                if act not in ("sound.nudge", "parameter.nudge") and not (
                        act == "page.nudge" and self.pages.mode in ("Device", "Mixer")):
                    self.listeners.notes_dirty = True
                if act in ("page.mode", "page.padMode", "edit.drums", "device.lock", "track.select", "track.bank",
                           "track.make_playable", "track.new_midi", "track.new_audio", "track.duplicate",
                           "arrange.stamp_scene", "view.back_to_arranger", "loop.punch", "loop.fit_clip",
                           "sound.kit", "sound.bank", "device.delete",
                           "pigments.bank", "pigments.rebuild", "browser.load_file", "synth.bind", "synth.insert",
                           "synth.prop", "synth.action", "synth.matrix") or act.startswith("drum.") or (
                               self.pages.mode == "Session" and act in ("page.bank", "page.axis")):
                    self.listeners.structure()
        now = time.monotonic()
        resync = session.resync.is_set()
        timeline_due = self.next_timeline is not None and now >= self.next_timeline
        if not (changed or resync or self.listeners.dirty or timeline_due) and now < self.next_state:
            return
        self.next_state = now + 0.015
        # Also covers Live versions without a view visibility listener.
        self._sync_workspace(song)
        mode = self.pages.mode
        # Some optional LOM properties have no listeners. Reconcile those at a low rate.
        reconcile = now >= self.reconcile_at
        if reconcile:
            self.reconcile_at = now + 1
        if self.looper.tick(song):
            changed = True
        if self.pages.places.tick_pending_load(song):
            changed = True
            self.listeners.structure()
        if self.looper.pending is not None or self.next_take:
            # Refresh take progress a few times a second while recording or overdubbing.
            if now >= self.next_take:
                changed = True
        due = (mode == "Browser" and self.pages.places.due is not None and now >= self.pages.places.due or
               self.pages.places.pending_load is not None and now >= self.pages.places.pending_load["ready_at"] or
               mode == "Step" and self.pages.steps.clip is not None and self.pages.steps.anchor
               and self.pages.steps.anchor[1]["running"] and now >= self.pages.steps.next_anchor or
               timeline_due)
        refresh = reconcile or changed or resync or due or self.listeners.dirty or self.previous is None
        if not refresh and mode == "Mixer" and self.pages.binding and self.pages.binding[0] == "Mixer":
            strips = self.pages.binding[-2]
            try:
                meter = (self.pages.generation, [self.pages.meter(t) for t in strips])
            except (AttributeError, RuntimeError, TypeError):
                self.listeners.structure()
                return
            if meter != self.last_meter:
                if session.incremental:
                    session.put_meter(*meter)
                    self.last_meter = meter
                else:
                    refresh = True
        if not refresh:
            return
        self.listeners.dirty = False
        # Share one read only after the command batch. Edits always resolve their targets afresh.
        try:
            route = performance_route(song)
        except LIVE_ERRORS:
            route = (None, ["Pad routing unavailable"])
        self.pages.sound.snapshot_route = route
        try:
            self._publish(session, song, now, route, reconcile, resync, mode_reply)
        finally:
            self.pages.sound.snapshot_route = None

    def _publish(self, session, song, now, route, reconcile, resync, mode_reply):
        mode, pad_mode = self.pages.mode, self.pages.pad_mode
        selected_track = song.view.selected_track
        try:
            same_track = selected_track == self.route_track
        except (RuntimeError, TypeError):
            same_track = False
        if reconcile or self.listeners.route_dirty or not same_track:
            self.listeners.route_dirty = False
            self.route_track = selected_track
            try:
                target = route[0]
                self.route_broken = target is None
                self.can_make_playable = can_make_playable(song, target)
            except (AttributeError, RuntimeError, TypeError, ValueError):
                self.route_broken = self.can_make_playable = False
        if (mode in ("Keys", "Chords") or pad_mode in ("Keys", "Chords")) and (reconcile or self.listeners.routing_dirty):
            self.listeners.routing_dirty = False
            try:
                target, notices = route[0], list(route[1])
                if target is not None and target != song.view.selected_track:
                    notices.insert(0, "Pads play " + str(target.name)[:48])
                self.keys_routing_notice = " · ".join(notices)
            except (AttributeError, RuntimeError, TypeError, ValueError):
                self.keys_routing_notice = "Pad routing unavailable"
        if (mode in ("Drum", "Step") or pad_mode == "Drum") and mode not in ("Keys", "Chords") and (reconcile or self.listeners.drums_dirty or self.drums is None):
            self.listeners.drums_dirty = False
            try:
                self.drums = self.drum_controls.snapshot(song, route)
            except LIVE_ERRORS:
                # Live can invalidate track/device wrappers while a Set is changing.
                self.drums = {"target": "", "status": "Drum routing unavailable", "pads": []}
        self.bind(song.view.selected_track)
        self.pages.route_track = route[0]
        self.pages.group_offset = self.track_offset
        playing = bool(song.is_playing)
        # Arrangement selection can change under the playhead even when no current clip is playing.
        viewing_timeline = mode == "Arrange" or self.pages.arranger and can_show_clip_view(self.pages)
        self.next_timeline = now + PLAYHEAD_REFRESH_INTERVAL if playing and viewing_timeline else None
        volume = self.track.mixer_device.volume
        try:
            page = self.pages.snapshot(song)
        except LIVE_ERRORS as error:
            # A missing optional browser binding or invalidated Live object leaves transport usable.
            self._log_page_error(error)
            self.pages.bind(("unavailable", self.pages.mode))
            page = dict(mode=self.pages.mode, generation=self.pages.generation,
                        title=self.pages.mode + " unavailable", footer=str(error)[:100])
        if pad_mode in ("Keys", "Chords") or mode in ("Keys", "Chords"):
            page["routingNotice"] = self.keys_routing_notice
            if mode in ("Keys", "Chords") and self.offers_playable(mode) and len(page.get("softLabels") or ()) == 8:
                page["softLabels"] = page["softLabels"][:7] + ["Make playable"]
        try:
            reuse = (self.listeners.notes_watched and not self.listeners.notes_dirty
                     and not (reconcile or resync or self.listeners.rebind or self.listener_binding is None))
            self.listeners.notes_dirty = False
            clip_view = self.clip_reader.snapshot(song, self.pages, bars=self.looper.bars, reuse_notes=reuse)
        except LIVE_ERRORS:
            self.listeners.notes_dirty = True
            clip_view = None
        take = self._take(song, now, route)
        if take is None and clip_view and (clip_view["recording"] or clip_view["overdub"]):
            # Live can record a Session slot outside the currently selected scene.
            self.next_take = now + 0.15
        state = dict(
            clipView=clip_view, playing=playing,
            tempo=float(song.tempo),
            selected=str(self.track.name)[:256],
            generation=self.generation,
            volume=self.pages.format_value(volume),
            drums=self.drums,
            page=page,
            timing=self.timing,
            scriptVersion=__version__,
            padMode=pad_mode,
            padNotes=None,
            padChords=None,
            padLabels=None,
            tracks=self._track_strip_snapshot(song),
            selectedColor=int(getattr(self.track, "color", 0) or 0),
            metronome=bool(getattr(song, "metronome", False)),
            autoArm=bool(getattr(song, "session_automation_record", False)),
            sessionRecord=bool(getattr(song, "session_record", False)),
            arrangementRecord=bool(getattr(song, "record_mode", False)),
            looping=bool(getattr(song, "loop", False)),
            deviceLocked=self.pages.locked_device is not None,
            follow=bool(getattr(song.view, "follow_song", False)),
            sound=self._sound(song),
            canMakePlayable=self.can_make_playable,
            looper=self.looper.state(song),
            take=take,
            arranger=self.pages.arranger,
            backToArranger=bool(getattr(song, "back_to_arranger", False)),
            punchIn=bool(getattr(song, "punch_in", False)),
            punchOut=bool(getattr(song, "punch_out", False)),
            canCaptureMidi=bool(getattr(song, "can_capture_midi", False)),
            reEnableAuto=bool(getattr(song, "re_enable_automation_enabled", False)),
            clock=self._song_clock(song),
            loadNotice=self.pages.places.load_notice,
            pigments=self._pigments(song, reconcile),
            pigmentsRead=self.pages.pigments.read_state,
            pigmentsRebuild=self.pages.pigments.rebuild_state,
            **self._synth(song, reconcile),
        )
        # Keep pad note/chord maps live when screens show Device/Mixer/Channel/Browser while pads are in Keys/Chords!
        if pad_mode == "Keys" and mode != "Keys":
            _, _, k_notes = self.pages.keys.compute(song)
            state["padNotes"] = k_notes
            state["padLabels"] = [note_label(n) for n in k_notes]
        elif pad_mode == "Chords" and mode != "Chords":
            _, _, _, ch_chords, ch_roots, ch_labels, _ = self.pages.chords.compute(song)
            state["padNotes"] = ch_roots
            state["padChords"] = ch_chords
            state["padLabels"] = ch_labels
        binding = (self.clip_reader.slot, self.clip_reader.clip, self.track, self.pages.generation,
                   self.drum_controls.generation, self.track_offset, self.pages.sound.generation)
        try:
            binding_same = binding == self.listener_binding
        except (RuntimeError, TypeError):
            binding_same = False
        if self.listeners.rebind or not binding_same:
            try:
                self.listeners.bind(song, self.pages, self.drum_controls, self.application)
                self.listener_binding = binding
            except LIVE_ERRORS:
                self.listeners.clear()
                self.listener_binding = None
        if resync:
            session.resync.clear()
        meter = None
        if page["mode"] == "Mixer":
            meter = (page["generation"], [row.get("meter", 0) for row in page.get("rows", [])])
            if session.incremental:
                for row in page.get("rows", []):
                    row.pop("meter", None)
        if resync or mode_reply or state != self.previous:
            self.revision += 1
            if self.previous is None or resync or not session.incremental:
                session.reply("snapshot", revision=self.revision, **state)
            else:
                changes = {key: value for key, value in state.items() if value != self.previous.get(key)}
                if mode_reply:
                    changes["page"] = page
                timing = {}
                if "selected" in changes:
                    timing = dict(start=self.listeners.selection_ns, ns=time.monotonic_ns())
                    self.listeners.selection_ns = None
                session.reply("delta", base=self.revision-1, revision=self.revision, changes=changes, **timing)
            self.previous = state
        if session.incremental and meter and (resync or meter != self.last_meter):
            session.put_meter(*meter)
        self.last_meter = meter
