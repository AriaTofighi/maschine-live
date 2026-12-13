"""Subscriptions owned by one control-surface session. All callbacks run on Live's thread."""
import time
from .pigments import locate
from . import native_synths
from .clip_view import can_show_clip_view, clip_view_target, performance_slot
from .drums import visible_rack


class StateListeners:
    def __init__(self):
        self.selection_ns = None
        self.count_in_ns = None
        self.subscriptions = []
        self.routing = []
        self.routing_key = None
        self.routing_tracks = ()
        # Each consumer of a routing or drum change clears its own flag.
        self.drums_dirty = True     # Drum pad snapshot
        self.routing_dirty = True   # Keys and Chords routing notice
        self.route_dirty = True     # Make playable availability
        self.notes_dirty = True
        self.notes_watched = False
        self.dirty = True
        self.rebind = True

    def changed(self, *args):
        self.dirty = True

    def notes_changed(self, *args):
        self.notes_dirty = True
        self.changed()

    def drums_changed(self, *args):
        self.drums_dirty = self.routing_dirty = self.route_dirty = True
        self.changed()

    def structure(self, *args):
        self.rebind = True
        self.notes_dirty = True
        self.drums_changed()

    def disconnect(self):
        self.clear()
        self.selection_ns = self.count_in_ns = None
        self.notes_watched = False
        self.structure()

    def clear(self):
        self._remove(self.subscriptions)
        self._remove(self.routing)
        self.routing_key = None
        self.routing_tracks = ()

    @staticmethod
    def _remove(subscriptions):
        for remove, callback in subscriptions:
            try:
                remove(callback)
            except (AttributeError, RuntimeError, TypeError, ValueError):
                pass  # The target can already have disappeared from the Set (incl. Boost.Python.ArgumentError).
        subscriptions.clear()

    def watch(self, obj, names, structural=False, drum=False, callback=None, bucket=None):
        if obj is None:
            return False
        added = False
        subscriptions = self.subscriptions if bucket is None else bucket
        callback = callback or (self.structure if structural else self.drums_changed if drum else self.changed)
        for prop in names.split():
            add = getattr(obj, "add_" + prop + "_listener", None)
            remove = getattr(obj, "remove_" + prop + "_listener", None)
            if add and remove:
                try:
                    add(callback)
                    subscriptions.append((remove, callback))
                    added = True
                except (RuntimeError, TypeError, ValueError):
                    pass

        return added

    def watch_pigments(self, device):
        """A Rack's Pigments: its parameters and the chain name carrying the id both feed the `pigments` state."""
        loc = locate(device)
        if loc is None:
            return
        if loc.pigments is not device:    # A bare Pigments is already watched as the device itself.
            self.watch(loc.pigments, "name")
            self.watch(loc.pigments, "parameters", True)
        if loc.chain is not None:
            self.watch(loc.chain, "name", True)

    def watch_synth(self, device, control):
        """A native synth: the parameter list of the synth a Rack wraps, its LOM properties, Wavetable's matrix rows, a
        Simpler's sample, and the parameters the host watches for its drawings and visibility rules."""
        loc = native_synths.locate(device)
        if loc is None:
            return
        synth = loc.synth
        if synth is not device:
            self.watch(synth, "name")
            self.watch(synth, "parameters", True)
        props = " ".join(name for name, _, _ in native_synths.PROPS.get(loc.cls, ()))
        if props:
            self.watch(synth, props)
        if loc.cls == "InstrumentVector":
            self.watch(synth, "visible_modulation_target_names", callback=self.matrix_changed(control))
        if loc.cls == "OriginalSimpler":
            self.watch(synth, "sample", True)
            self.watch(getattr(synth, "sample", None), "file_path")
        for bank in control.banks.values():
            if native_synths.same(bank.synth, synth):
                try:
                    params, _ = bank.watched()
                except native_synths.LIVE_ERRORS:
                    continue
                for param in params:
                    self.watch(param, "value is_enabled automation_state")

    def matrix_changed(self, control):
        def changed(*args):
            control.matrix_dirty = True
            self.changed()
        return changed

    def _bind_routing(self, song, keys, drums):
        # These registrations depend on the MIDI tracks and page family, not the selection.
        # Keep live references so a deleted track cannot alias a new one via a recycled id.
        tracks = getattr(song, "tracks", ()) if keys or drums else ()
        midi = tuple(t for t in tracks if t.has_midi_input)
        armable = tuple(t.can_be_armed for t in midi) if keys else ()
        key = (keys, drums, armable)
        if (self.routing_key == key and len(midi) == len(self.routing_tracks) and
                all(t is old for t, old in zip(midi, self.routing_tracks))):
            return
        self._remove(self.routing)
        routing = "arm current_monitoring_state input_routing_type input_routing_channel"
        # Keep callbacks distinct from selected-track registrations on the same property.
        callback = self.structure if drums else self.drums_changed

        def changed(*args):
            callback()

        for index, item in enumerate(midi):
            if drums:
                self.watch(item, routing + " devices", callback=changed, bucket=self.routing)
            if keys and armable[index]:
                self.watch(item, "name" if drums else routing + " name", callback=changed, bucket=self.routing)
        self.routing_tracks = midi
        self.routing_key = key

    def bind(self, song, pages, drums, application=None):
        self._remove(self.subscriptions)
        self.rebind = False
        watch = self.watch
        if application:
            try:
                view = application().view
                remove = view.remove_is_view_visible_listener
                view.add_is_view_visible_listener("Arranger", self.changed)
                self.subscriptions.append((lambda callback: remove("Arranger", callback), self.changed))
            except (AttributeError, RuntimeError, TypeError, ValueError):
                pass
        track = song.view.selected_track
        watch(song, "is_playing tempo metronome session_automation_record session_record arrangement_overdub "
                    "loop loop_start loop_length record_mode signature_numerator signature_denominator "
                    "back_to_arranger punch_in punch_out can_capture_midi re_enable_automation_enabled")
        watch(song, "cue_points")
        def count_changed(*args):
            self.count_in_ns = time.monotonic_ns() if song.is_counting_in else None
            self.changed()
        watch(song, "is_counting_in", callback=count_changed)
        watch(song, "tracks visible_tracks return_tracks scenes", True)
        def selection_changed(*args):
            self.selection_ns = time.monotonic_ns()
            self.structure()
        watch(song.view, "selected_track", callback=selection_changed)
        watch(song.view, "selected_scene highlighted_clip_slot detail_clip", True)
        watch(song.view, "follow_song")
        watch(track, "name color mute solo arm", drum=pages.mode in ("Drum", "Keys", "Chords", "Step"))
        watch(track.mixer_device, "volume panning")
        watch(track.mixer_device.volume, "value automation_state")
        watch(getattr(track.mixer_device, "panning", None), "value")
        mode = pages.mode
        # Group LEDs and playable pads are independent of the active screen.
        visible = getattr(song, "visible_tracks", None)
        groups = list(visible if visible is not None else getattr(song, "tracks", ()))[pages.group_offset:pages.group_offset + 8]
        for item in groups:
            if item != track:
                watch(item, "mute color")
        self.notes_watched = False
        if can_show_clip_view(pages):
            slot, clip, owner = clip_view_target(song, pages)
            watch(slot, "has_clip", True)
            highlighted = getattr(song.view, "highlighted_clip_slot", None)
            if highlighted != slot:
                watch(highlighted, "has_clip", True)
            self.notes_watched = watch(clip, "notes", callback=self.notes_changed)
            watch(clip, "looping loop_start loop_end length playing_status is_recording is_overdubbing name color")
            if mode == "Arrange" and pages.arranger:
                watch(clip, "start_marker start_time end_time")
                watch(track, "back_to_arranger")
            route = pages.route_track or track
            if not pages.arranger and getattr(route, "has_midi_input", False):
                watch(route, "playing_slot_index", True)
                playing_slot = performance_slot(song, route)
                if playing_slot != slot and playing_slot != highlighted:
                    watch(playing_slot, "has_clip", True)
                if getattr(playing_slot, "has_clip", False) and playing_slot.clip != clip:
                    watch(playing_slot.clip, "is_recording is_overdubbing", True)
            drum_target, drum_rack = drums.binding[:2] if drums.binding else (None, None)
            if owner != drum_target or pages.pad_mode != "Drum":
                watch(owner, "devices", True)
                rack = visible_rack(getattr(owner, "devices", ()))
                if rack is not None and rack != drum_rack:
                    watch(rack, "visible_drum_pads", True)
                    watch(getattr(rack, "view", None), "selected_drum_pad")
                    for pad in rack.visible_drum_pads:
                        watch(pad, "name")
                        watch(pad, "chains", True)
                        for chain in pad.chains[:1]:
                            watch(chain, "color")
        if mode == "Arrange":
            for item in pages.arrange.visible_tracks(song):
                if item != track:
                    watch(item, "name solo arm" if item in groups else "name color mute solo arm")
                watch(item, "arrangement_clips", True)
        if mode == "Mixer":
            for strip in pages.strips(song):
                watch(strip, "solo arm" if strip in groups else "mute solo arm color")
                if strip != track:
                    watch(strip, "name")
                watch(strip.mixer_device, "sends", True)
                param = pages.mixer_param(strip)
                if param != track.mixer_device.volume:
                    watch(param, "value is_enabled automation_state")
        elif mode == "Channel":
            watch(track.mixer_device, "sends", True)
            for param in pages.channel_parameters(song):
                if param is not None and param != track.mixer_device.volume:
                    watch(param, "value is_enabled automation_state")
            if getattr(pages.studio, "kind", "") == "Automation" and not pages.arranger:
                from .studio import target as studio_target
                watch(studio_target(song, False), "playing_status looping loop_start loop_end length is_recording is_overdubbing")
        elif mode == "Device":
            watch(track, "devices", True)
            watch(track.view, "selected_device", True)
            device = pages.device(song)
            watch(device, "name")
            watch(device, "parameters visible_macro_count", True)
            self.watch_pigments(device)
            self.watch_synth(device, pages.synth)
            for param in pages.device_parameters(device):
                watch(param, "name value is_enabled automation_state")
        elif mode == "Session" and pages.song_pads.kind == "Sections":
            for cue in getattr(song, "cue_points", ()):
                watch(cue, "name time")
        elif mode == "Session" and pages.song_pads.kind == "Patterns":
            start = pages.song_pads.offset
            for slot in list(getattr(track, "clip_slots", ()))[start:start+16]:
                watch(slot, "has_clip", True)
                if slot.has_clip:
                    watch(slot.clip, "name color playing_status")
        elif mode == "Session":
            tracks, scenes, slots = pages.launcher.grid(song)
            for item in tracks + scenes:
                watch(item, "name color")
            for slot in slots:
                watch(slot, "has_clip", True)
                watch(slot, "is_triggered playing_status")
                if slot and slot.has_clip:
                    watch(slot.clip, "name color playing_status is_triggered")
        keys = mode in ("Keys", "Chords") or pages.pad_mode in ("Keys", "Chords")
        drum_page = mode in ("Drum", "Step") or (pages.pad_mode == "Drum" and mode not in ("Keys", "Chords"))
        self._bind_routing(song, keys, drum_page)
        if keys:
            watch(song, "root_note scale_name scale_mode scale_intervals")
        if mode == "Step":
            watch(song.view.highlighted_clip_slot, "has_clip", True)
            watch(pages.steps.clip, "notes looping loop_start loop_end playing_status")
        if mode in ("Drum", "Keys", "Chords") and pages.sound.binding:
            # The knobs follow the sound: refresh when its values or the focused drum pad change.
            watch(pages.sound.device, "parameters", True)
            self.watch_pigments(pages.sound.device)
            self.watch_synth(pages.sound.device, pages.synth)
            for param in pages.sound.params:
                watch(param, "value is_enabled automation_state")
        if drum_page:
            if drums.binding:
                target, rack, slot, clip = drums.binding[:4]
                watch(target, "color is_frozen", drum=True)
                if target != track:
                    watch(target, "name", drum=True)
                watch(rack, "visible_drum_pads", True)
                watch(getattr(rack, "view", None), "selected_drum_pad", drum=True)
                for pad in getattr(rack, "visible_drum_pads", ()):
                    watch(pad, "name mute solo", drum=True)
                    watch(pad, "chains", True)
                    for chain in pad.chains[:1]:
                        watch(chain, "color", drum=True)
                watch(slot, "has_clip", True)
                watch(slot, "is_triggered", drum=True)
                watch(clip, "playing_status", drum=True)
