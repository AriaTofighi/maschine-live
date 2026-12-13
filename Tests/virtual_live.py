"""Drive the production session worker and transport with an in-memory Live Song."""
from pathlib import Path
import select
import sys
import time
from types import SimpleNamespace

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "live"))
from MK3Live.connection import Connection
from MK3Live.controller import Transport


class Parameter:
    min = 0.0
    max = 1.0
    value = 0.5
    touched = False

    def begin_gesture(self):
        assert not self.touched
        self.touched = True

    def end_gesture(self):
        assert self.touched
        self.touched = False

    def str_for_value(self, value):
        return "%.4f" % value


def track(name):
    return SimpleNamespace(name=name, mixer_device=SimpleNamespace(volume=Parameter()))


class Song:
    is_playing = False
    tempo = 126.5
    view = SimpleNamespace(selected_track=track("Drums"))

    def continue_playing(self):
        self.is_playing = True

    def stop_playing(self):
        self.is_playing = False
        self.view.selected_track.name = "Stopped from MK3"


class Observable:
    """Live's `add_<prop>_listener` / `remove_<prop>_listener` for any property; `fire(prop)` calls them."""

    def __getattr__(self, name):
        if name == "_listeners":
            raise AttributeError(name)
        for prefix in ("add_", "remove_"):
            if name.startswith(prefix) and name.endswith("_listener"):
                prop = name[len(prefix):-len("_listener")]
                listeners = self.__dict__.setdefault("_listeners", {}).setdefault(prop, [])
                return listeners.append if prefix == "add_" else listeners.remove
        raise AttributeError(name)

    def listener_count(self, prop):
        return len(self.__dict__.get("_listeners", {}).get(prop, ()))

    def fire(self, prop):
        for callback in list(self.__dict__.get("_listeners", {}).get(prop, ())):
            callback()


class PluginParameter(Observable, Parameter):
    """A VST3 parameter as Live reports it: display name, automation state, quantised steps."""

    def __init__(self, name, value=0.5, lo=0.0, hi=1.0, items=()):
        self.name = self.original_name = name
        self.min, self.max, self.value = lo, hi, value
        self.is_enabled = True
        self.automation_state = 0
        self.value_items = tuple(items)
        self.is_quantized = bool(items)

    def str_for_value(self, value):
        if self.value_items:
            return self.value_items[max(0, min(len(self.value_items) - 1, int(round(value))))]
        return "%.2f" % value


class FakeDevice(Observable):
    can_have_chains = False
    can_have_drum_pads = False
    class_name = "PluginDevice"
    class_display_name = ""
    type = 1
    visible_macro_count = 0

    def __init__(self, name, parameters=()):
        self.name = name
        self.parameters = list(parameters)
        self.canonical_parent = None


def pigments_device(count=129, macros=("Timbre", "Time", "Unstable", "FX")):
    """Pigments with `count` parameters: Device On, four renamed Macros, then `Param n`."""
    names = ["Device On"] + list(macros) + ["Param %d" % i for i in range(len(macros) + 1, count)]
    device = FakeDevice("Pigments", [PluginParameter(n, 1.0 if i == 0 else 0.25) for i, n in enumerate(names[:count])])
    device.class_display_name = "Pigments"
    return device


class FakeChain(Observable):
    def __init__(self, name, devices):
        self.name = name
        self.devices = list(devices)
        self.canonical_parent = None
        for device in self.devices:
            device.canonical_parent = self

    def delete_device(self, index):
        del self.devices[index]


class FakeRack(FakeDevice):
    can_have_chains = True
    class_name = "InstrumentGroupDevice"

    def __init__(self, name, chains):
        super().__init__(name, [PluginParameter("Device On", 1.0)])
        self.chains = list(chains)
        for chain in self.chains:
            chain.canonical_parent = self


def mk3_rack(rack_id="3fa2c19e0b4d", name="MK3 Pigments", pigments=None):
    """The Rack the MK3 writes: one chain named `Pigments · <id>` holding one Pigments."""
    chain = FakeChain("Pigments · " + rack_id if rack_id else "Pigments", [pigments or pigments_device()])
    return FakeRack(name, [chain])


class FakeTrack(Observable):
    can_be_armed = False
    has_midi_input = True
    has_audio_input = False
    is_frozen = False
    color = 0
    mute = solo = arm = False

    def __init__(self, name, devices=(), song=None):
        self.name = name
        self.devices = list(devices)
        self.clip_slots = []
        self.mixer_device = SimpleNamespace(volume=PluginParameter("Volume", 0.5), sends=[])
        self.view = SimpleNamespace(selected_device=self.devices[0] if self.devices else None)
        self.canonical_parent = song
        for device in self.devices:
            device.canonical_parent = self

    def delete_device(self, index):
        gone = self.devices.pop(index)
        if self.view.selected_device is gone:
            self.view.selected_device = None
        self.canonical_parent.log.append(("delete", self.name, gone.name))


class FakeSong(Observable):
    """Tracks, a selected track, undo steps that restore device lists, and Song.move_device."""
    is_playing = False
    tempo = 120.0
    scenes = ()

    def __init__(self, *tracks):
        self.tracks = list(tracks)
        self.visible_tracks = self.tracks
        self.return_tracks = []
        self.master_track = FakeTrack("Master", song=self)
        self.log = []
        self.undo_stack = []
        self.depth = 0
        self.can_undo = False
        self.view = SimpleNamespace(selected_track=self.tracks[0], highlighted_clip_slot=None, selected_scene=None,
                                    detail_clip=None, follow_song=False, select_device=self._select_device)
        for item in self.tracks:
            item.canonical_parent = self

    def _select_device(self, device):
        owner = device
        while owner is not None and owner not in self.tracks:
            owner = owner.canonical_parent
        owner.view.selected_device = device
        self.log.append(("select_device", device.name))

    def _devices(self):
        return [(t, list(t.devices)) for t in self.tracks]

    def begin_undo_step(self):
        if self.depth == 0:
            self.pending = self._devices()
        self.depth += 1

    def end_undo_step(self):
        self.depth -= 1
        if self.depth == 0:
            self.undo_stack.append(self.pending)
            self.can_undo = True

    def undo(self):
        for item, devices in self.undo_stack.pop():
            item.devices[:] = devices
            for device in devices:
                device.canonical_parent = item
            if item.view.selected_device not in devices:
                item.view.selected_device = None
        self.can_undo = bool(self.undo_stack)
        self.log.append(("undo",))

    def move_device(self, device, target, index):
        for item in self.tracks:
            if device in item.devices:
                item.devices.remove(device)
        target.devices.insert(index, device)
        device.canonical_parent = target
        self.log.append(("move", device.name, target.name, index))


class FakeBrowser:
    """User Library with loadable presets. `load_item` lands where Live would put the device."""

    def __init__(self, song):
        self.song = song
        self.hotswap_target = None
        self.misdirect = None          # Load onto this track instead of the selected one.
        self.after_selected = False    # Insert after the target's selected device, not at the end.
        # Real Live: a MIDI track holds one instrument, so loading one replaces the existing instrument in place.
        self.replace_instrument = False
        self.aliased_wrapper = False
        self.presets = {}
        scratch = SimpleNamespace(name="_Scratch", is_folder=True, is_loadable=False, iter_children=[])
        self.scratch = scratch
        self.user_library = SimpleNamespace(name="User Library", uri="userlibrary:", is_folder=True, is_loadable=False,
                                            iter_children=[SimpleNamespace(name="Presets", is_folder=True, is_loadable=False,
                                                                           iter_children=[scratch])])
        self.user_folders = []

    def add_preset(self, name, rack_id, rack_name="Scratch"):
        item = SimpleNamespace(name=name, uri="query:" + name, is_folder=False, is_loadable=True, is_device=False,
                               iter_children=[], rack_id=rack_id, rack_name=rack_name)
        self.scratch.iter_children.append(item)
        return item

    def stop_preview(self):
        pass

    def preview_item(self, item):
        pass

    def load_item(self, item):
        target = self.misdirect or self.song.view.selected_track
        rack = mk3_rack(item.rack_id, item.rack_name)
        if self.replace_instrument:
            current = next((i for i, d in enumerate(target.devices) if getattr(d, "can_have_chains", False)), None)
            if current is not None:
                if self.aliased_wrapper:
                    # Live 12.4: the replacement's wrapper compares equal to the replaced instrument's.
                    rack.__class__ = type("AliasedRack", (type(rack),), {
                        "__eq__": lambda me, other, old=target.devices[current]: other is me or other is old,
                        "__hash__": object.__hash__})
                target.devices[current].canonical_parent = None
                target.devices[current] = rack
                rack.canonical_parent = target
                self.song.log.append(("load", item.name, target.name))
                return
        index = len(target.devices)
        if self.after_selected and target.view.selected_device in target.devices:
            index = target.devices.index(target.view.selected_device) + 1
        target.devices.insert(index, rack)
        rack.canonical_parent = target
        self.song.log.append(("load", item.name, target.name))


class FakeApplication:
    """Live's Application.view: `toggle_browse` leaves Hot-Swap."""

    def __init__(self, browser):
        self.browser = browser
        self.browse_mode = False
        self.view = SimpleNamespace(browse_mode=False, toggle_browse=self.toggle_browse, show_view=lambda name: None,
                                    focus_view=lambda name: None, is_view_visible=lambda name: False)

    def toggle_browse(self):
        self.browser.hotswap_target = None


if __name__ == "__main__":
    connection = Connection(Path(sys.argv[1]), int(sys.argv[2]))
    connection.start()
    transport, song = Transport(), Song()
    if "--slow-command" in sys.argv:
        def slow_play():
            time.sleep(1.7)  # Longer than the former retry/disconnect deadline.
            song.is_playing = True
        song.continue_playing = slow_play
    deadline = time.monotonic() + (4200 if "--benchmark" in sys.argv else 8)
    try:
        while time.monotonic() < deadline:
            connection.tick(transport, song)
            if "--loopback" in sys.argv and connection.active:
                # Wake on a command rather than burning a core spinning or waiting for a timer.
                select.select([connection.active.sock], [], [], 0.05)
            else:
                time.sleep(0.010 if "--benchmark" in sys.argv else 0.012)
            if song.view.selected_track.name == "Stopped from MK3":
                assert len(transport.queue_wait_ms) == 4 and min(transport.queue_wait_ms) >= 0
                time.sleep(0.1)
                break
        else:
            sys.exit("transport exchange timed out")
    finally:
        connection.stop()
