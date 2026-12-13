"""Read and revalidate the MK3 performance route on Live's control-surface thread."""


def performance_route(song):
    armed, monitors = [], []
    for track in song.tracks:
        if not track.has_midi_input or not track.can_be_armed:
            continue
        if not _receives_performance(track):
            continue
        if track.arm:
            armed.append(track)
        elif track.current_monitoring_state == 0:
            monitors.append(track)
    notices = []
    if monitors:
        more = " +%d" % (len(monitors) - 1) if len(monitors) > 1 else ""
        notices.append("Monitor In: " + str(monitors[0].name)[:32] + more)
    if len(armed) != 1:
        notices.insert(0, "%d armed MK3 tracks" % len(armed))
        return None, notices
    track = armed[0]
    if track.current_monitoring_state == 2:
        notices.insert(0, "Recording only")
    return track, notices


PERFORMANCE_INPUT = "MK3 Performance"


def _receives_performance(track):
    return (track.input_routing_type.display_name in (PERFORMANCE_INPUT, "All Ins") and
            track.input_routing_channel.display_name in ("All Channels", "Ch. 1", "1"))


def can_make_playable(song, route_target=None):
    """True when the selected track could play the pads but doesn't yet."""
    track = song.view.selected_track
    if not (getattr(track, "has_midi_input", False) and getattr(track, "can_be_armed", False)) or track.is_frozen:
        return False
    return route_target is None or route_target != track


def make_playable(song):
    """Route MK3 Performance to the selected MIDI track, set Monitor to Auto and arm it.

    Disarms only other tracks that also receive the MK3 notes, so the route has one target.
    Returns (ok, message) for the on-screen confirmation.
    """
    track = song.view.selected_track
    if not getattr(track, "has_midi_input", False) or not getattr(track, "can_be_armed", False):
        return False, "Select a MIDI track to play"
    if track.is_frozen:
        return False, "Unfreeze " + str(track.name)[:32] + " first"
    source = next((t for t in track.available_input_routing_types if t.display_name == PERFORMANCE_INPUT), None)
    if source is None:
        return False, "Turn on Track for MK3 Performance in Live's MIDI settings"
    disarmed = 0
    song.begin_undo_step()
    try:
        if track.input_routing_type.display_name != PERFORMANCE_INPUT:
            track.input_routing_type = source
        channel = next((c for c in track.available_input_routing_channels if c.display_name == "All Channels"), None)
        if channel is not None and track.input_routing_channel.display_name != "All Channels":
            track.input_routing_channel = channel
        track.current_monitoring_state = 1  # Auto
        for other in song.tracks:
            if (other != track and other.has_midi_input and other.can_be_armed and other.arm and
                    _receives_performance(other)):
                other.arm = False
                disarmed += 1
        track.arm = True
    finally:
        song.end_undo_step()
    message = "Pads play " + str(track.name)[:32]
    if disarmed:
        message += " · disarmed %d other track%s" % (disarmed, "" if disarmed == 1 else "s")
    return True, message


def group_slot(index):
    letter = "ABCDEFGH"[index % 8]
    return letter if index < 8 else "%d%s" % (index // 8 + 1, letter)


def create_playable_midi_track(song):
    """Create a new MIDI track at the end of the Set, select it, and make it playable."""
    creator = getattr(song, "create_midi_track", None)
    if not callable(creator):
        return False, "Live can't create a MIDI track here"
    begin_undo = getattr(song, "begin_undo_step", None)
    end_undo = getattr(song, "end_undo_step", None)
    undo_started = callable(begin_undo) and callable(end_undo)
    if undo_started:
        begin_undo()
    try:
        new_track = creator(-1)
        if new_track is None:
            after = list(getattr(song, "tracks", ()) or ())
            if after:
                new_track = after[-1]
        if new_track is None:
            return False, "Couldn't find the new MIDI track"
        song.view.selected_track = new_track
        # Route MK3 Performance + Monitor Auto + exclusive MK3 arm when available.
        avail_types = list(getattr(new_track, "available_input_routing_types", ()) or ())
        source = next((t for t in avail_types if getattr(t, "display_name", None) == PERFORMANCE_INPUT), None)
        if source is not None and getattr(getattr(new_track, "input_routing_type", None), "display_name", None) != PERFORMANCE_INPUT:
            new_track.input_routing_type = source
        avail_ch = list(getattr(new_track, "available_input_routing_channels", ()) or ())
        channel = next((c for c in avail_ch if getattr(c, "display_name", None) == "All Channels"), None)
        if channel is not None and getattr(getattr(new_track, "input_routing_channel", None), "display_name", None) != "All Channels":
            new_track.input_routing_channel = channel
        if hasattr(new_track, "current_monitoring_state"):
            new_track.current_monitoring_state = 1  # Auto
        for other in getattr(song, "tracks", ()) or ():
            if other != new_track and getattr(other, "has_midi_input", False) and getattr(other, "can_be_armed", False) and getattr(other, "arm", False):
                try:
                    if _receives_performance(other):
                        other.arm = False
                except (AttributeError, RuntimeError, TypeError):
                    other.arm = False
        if getattr(new_track, "can_be_armed", True):
            new_track.arm = True
    except (AttributeError, IndexError, RuntimeError, TypeError, ValueError):
        return False, "Live couldn't create a MIDI track"
    finally:
        if undo_started:
            end_undo()
    visible = list(getattr(song, "visible_tracks", song.tracks))
    slot = group_slot(visible.index(new_track)) if new_track in visible else "end"
    return True, "New MIDI track · %s · " % slot + str(getattr(new_track, "name", "") or "MIDI")[:24]


def visible_rack(devices):
    for device in devices:
        if device.can_have_drum_pads and len(device.visible_drum_pads) == 16:
            return device
        if device.can_have_chains:
            for chain in device.chains:
                nested = visible_rack(chain.devices)
                if nested is not None:
                    return nested
    return None


class DrumControls:
    def __init__(self):
        self.reference = None
        self.binding = None
        self.generation = 0

    def snapshot(self, song, route=None):
        track, notices = route or performance_route(song)
        notices = list(notices)
        rack = slot = clip = None
        pads = []
        scene_number = 0
        record = ""
        if self.reference is not None:
            try:
                in_song = self.reference in song.tracks
            except (RuntimeError, TypeError):
                in_song = False
            if not in_song:
                self.reference = None
        source = track if track is not None else self.reference
        candidate = song.view.selected_track if track is None else None
        can_reference = candidate is not None and candidate in song.tracks and visible_rack(candidate.devices) is not None
        if source is not None:
            rack = visible_rack(source.devices)
            if track is None:
                notices.append("Layout: " + str(source.name)[:32])
            if rack is None:
                notices.insert(0, "Fixed bank · no visible Drum Rack")
            else:
                selected = rack.view.selected_drum_pad
                for pad in sorted(rack.visible_drum_pads, key=lambda p: p.note):
                    chains = pad.chains
                    pads.append(dict(note=int(pad.note), name=str(pad.name)[:32],
                                     occupied=bool(chains), selected=pad == selected,
                                     muted=bool(pad.mute), solo=bool(pad.solo),
                                     color=int(chains[0].color if chains else source.color)))
        if track is not None:
            scenes = list(song.scenes)
            if song.view.selected_scene in scenes:
                index = scenes.index(song.view.selected_scene)
                scene_number = index + 1
                slot = track.clip_slots[index]
                clip = slot.clip if slot.has_clip else None
                if not track.is_frozen and not slot.is_triggered:
                    if clip is None:
                        record = "start"
                    elif clip.is_recording:
                        record = "finish"
        binding = (track, rack, slot, clip, record, tuple(p["note"] for p in pads), candidate, can_reference)
        try:
            same = binding == self.binding
        except (RuntimeError, TypeError):
            same = False
        if not same:
            self.binding = binding
            self.generation += 1
        return dict(target=str(track.name)[:48] if track is not None else "",
                    status=" · ".join(notices), pads=pads, scene=scene_number,
                    layoutTrack=str(source.name)[:48] if source is not None else "", canReference=can_reference,
                    record=record, generation=self.generation)

    def apply(self, cmd, song, arranger=False, mode=None):
        # A mouse edit can have arrived since the last snapshot was sent.
        state = self.snapshot(song)
        if cmd.get("generation") != self.generation:
            return False
        target, rack, slot, clip, _, _, candidate, can_reference = self.binding
        action = cmd.get("action")
        if action == "drum.reference" and can_reference:
            self.reference = candidate
            return True
        if action == "drum.bank" and rack is not None:
            step = cmd.get("delta")
            if type(step) is not int or step not in (-1, 1):
                return False
            view = rack.view
            view.drum_pads_scroll_position = max(0, min(28, view.drum_pads_scroll_position + 4 * step))
            return True
        if action == "drum.step" and rack is not None:
            # The 4-D encoder steps through the 16 pads shown; the knobs follow the selected pad.
            step = cmd.get("delta")
            if type(step) is not int or not step or abs(step) > 64:
                return False
            pads = sorted(rack.visible_drum_pads, key=lambda p: int(p.note))
            current = rack.view.selected_drum_pad
            index = pads.index(current) if current in pads else (-1 if step > 0 else len(pads))
            rack.view.selected_drum_pad = pads[max(0, min(len(pads) - 1, index + step))]
            return True
        if action in ("drum.mute", "drum.solo", "drum.select", "drum.clear") and rack is not None:
            note = cmd.get("note")
            if type(note) is not int:
                return False
            pad = next((p for p in rack.visible_drum_pads if int(p.note) == note), None)
            if pad is None:
                return False
            if action == "drum.mute":
                pad.mute = not pad.mute
                return True
            if action == "drum.solo":
                pad.solo = not pad.solo
                return True
            if action == "drum.select":
                rack.view.selected_drum_pad = pad
                return True
            if action == "drum.clear":
                if arranger:
                    from . import arrangement
                    detail = getattr(song.view, "detail_clip", None)
                    if detail is not None and detail in getattr(target, "arrangement_clips", ()):
                        target_clip = detail
                    else:
                        target_clip = arrangement.clip_at(song, target)
                else:
                    target_slot = getattr(song.view, "highlighted_clip_slot", None) or slot
                    target_clip = target_slot.clip if target_slot is not None and getattr(target_slot, "has_clip", False) else clip
                if target_clip is None or not getattr(target_clip, "is_midi_clip", False):
                    return False
                span = max(1.0, float(getattr(target_clip, "length", 0.0) or 0.0),
                           float(getattr(target_clip, "loop_end", 0.0) or 0.0))
                existing = list(target_clip.get_notes_extended(note, 1, 0, span))
                if not existing:
                    return True
                song.begin_undo_step()
                try:
                    target_clip.remove_notes_by_id(tuple(n.note_id for n in existing))
                finally:
                    song.end_undo_step()
                return True
        if action == "drum.record.start" and state["record"] == "start":
            slot.fire()
            return True
        if action == "drum.record.finish" and state["record"] == "finish":
            slot.fire()
            return True
        return False
