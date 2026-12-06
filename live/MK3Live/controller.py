"""All Live object references belong to the control-surface thread."""
from collections import OrderedDict, deque
import queue
import time

from .drums import DrumControls, performance_route
from .pages import Pages
from .listeners import StateListeners
from . import __version__


class Transport:
    def __init__(self, highlight=None, browser=None, library_config=None):
        self.pages = Pages(highlight, browser, library_config)
        self.session = None
        self.timing = ""
        self.last_id = 0
        self.results = OrderedDict()
        self.previous = None
        self.next_state = 0
        self.drum_controls = DrumControls()
        self.drums = None
        self.keys_routing_notice = ""
        self.listeners = StateListeners()
        self.reconcile_at = 0
        self.listener_binding = None
        self.track = None
        self.generation = 0
        self.touch = None
        self.touch_deadline = 0
        self.queue_wait_ms = deque(maxlen=512)

    def end_touch(self):
        previous, self.touch = self.touch, None
        if previous is not None:
            try:
                previous[1].end_gesture()
            except (AttributeError, RuntimeError, TypeError, ValueError):
                pass

    def disconnect(self):
        try:
            self.end_touch()
        finally:
            self.listeners.clear()
            self.listener_binding = None
            self.listeners.structure()
            self.drums = None
            self.pages.close()
            self.pages.mode = "Drum"
            self.session = None
            self.track = None
            self.results.clear()
            self.drum_controls = DrumControls()

    def bind(self, track):
        try:
            same = track == self.track
        except (RuntimeError, TypeError):
            same = False
        if not same:
            self.end_touch()
            self.track = track
            self.generation += 1

    def apply(self, cmd, song):
        action = cmd.get("action")
        if isinstance(action, str) and action.startswith("page."):
            return self.pages.apply(cmd, song)
        if action == "transport.play":
            if not song.is_playing:
                song.start_playing()
            return True
        if action == "transport.stop":
            if song.is_playing:
                song.stop_playing()
            return True
        if isinstance(action, str) and action.startswith("drum."):
            return self.drum_controls.apply(cmd, song)
        if action == "edit.drums":
            matches = [t for t in song.tracks if t.name == cmd.get("track")]
            if len(matches) != 1:
                return False
            song.view.selected_track = matches[0]
            return self.pages.apply({"action": "page.mode", "mode": "Drum"}, song)
        if action == "transport.tap":
            song.tap_tempo()
            return True
        if action == "edit.undo":
            if song.can_undo:
                song.undo()
            return True
        if action == "edit.redo":
            if song.can_redo:
                song.redo()
            return True
        if cmd.get("target") != "volume" or cmd.get("generation") != self.generation:
            return False
        param = self.track.mixer_device.volume
        token = cmd.get("gesture")
        if action == "gesture.begin" and isinstance(token, str) and token:
            self.end_touch()
            param.begin_gesture()
            self.touch = token, param
            self.touch_deadline = time.monotonic() + 0.75
            return True
        if token and (self.touch is None or self.touch[0] != token):
            return False
        if action == "gesture.held" and token:
            self.touch_deadline = time.monotonic() + 0.75
            return True
        if action == "gesture.end" and token:
            self.end_touch()
            return True
        steps = cmd.get("delta")
        if action == "parameter.nudge" and type(steps) is int and abs(steps) <= 1024:
            value = param.value + steps * (param.max - param.min) / 127
            param.value = max(param.min, min(param.max, value))
            return True
        return False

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
        self.pages.expire()
        if self.touch is not None and time.monotonic() >= self.touch_deadline:
            self.end_touch()
        deadline = time.monotonic() + 0.002
        changed = False
        for _ in range(32):
            if time.monotonic() >= deadline or session.closed.is_set():
                break
            try:
                queued_at, cmd = session.commands.get_nowait()
            except queue.Empty:
                break
            self.queue_wait_ms.append((time.monotonic() - queued_at) * 1000)
            cid = cmd.get("id")
            if type(cid) is not int or cid < 1:
                session.close()
                return
            if cid in self.results:
                session.reply("result", id=cid, ok=self.results[cid])
                continue
            if cid != self.last_id + 1:
                session.close()
                return
            applied_start = time.monotonic_ns()
            try:
                self.bind(song.view.selected_track)
                ok = self.apply(cmd, song)
            except Exception:
                ok = False
            self.results[cid] = ok
            self.last_id = cid
            if len(self.results) > 128:
                self.results.popitem(last=False)
            session.reply("result", id=cid, ok=ok, arrivedNs=int(queued_at * 1e9), applyNs=applied_start,
                          finishNs=time.monotonic_ns(), depth=session.commands.qsize())
            if cmd.get("action") not in ("page.held", "gesture.held"):
                changed = True
                if cmd.get("action") in ("page.mode", "edit.drums") or str(cmd.get("action")).startswith("drum."):
                    self.listeners.structure()
        now = time.monotonic()
        resync = session.resync.is_set()
        if not (changed or resync or self.listeners.dirty) and now < self.next_state:
            return
        self.next_state = now + 0.015
        mode = self.pages.mode
        # Some optional LOM properties have no listeners. Reconcile those at a low rate.
        reconcile = now >= self.reconcile_at
        if reconcile:
            self.reconcile_at = now + 1
        due = (mode == "Browser" and self.pages.places.due is not None and now >= self.pages.places.due or
               mode == "Step" and self.pages.steps.clip is not None and self.pages.steps.anchor
               and self.pages.steps.anchor[1]["running"] and now >= self.pages.steps.next_anchor)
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
        if mode == "Keys" and (reconcile or self.listeners.drums_dirty):
            self.listeners.drums_dirty = False
            try:
                target, notices = performance_route(song)
                if target is not None and target != song.view.selected_track:
                    notices.insert(0, "Pads play " + str(target.name)[:48])
                self.keys_routing_notice = " · ".join(notices)
            except (AttributeError, RuntimeError, TypeError, ValueError):
                self.keys_routing_notice = "Pad routing unavailable"
        if mode in ("Drum", "Step") and (reconcile or self.listeners.drums_dirty or self.drums is None):
            self.listeners.drums_dirty = False
            try:
                self.drums = self.drum_controls.snapshot(song)
            except (AttributeError, IndexError, RuntimeError, TypeError, ValueError):
                # Live can invalidate track/device wrappers while a Set is changing.
                self.drums = {"target": "", "status": "Drum routing unavailable", "pads": []}
        self.bind(song.view.selected_track)
        volume = self.track.mixer_device.volume
        try:
            page = self.pages.snapshot(song)
        except (AttributeError, RuntimeError, IndexError, TypeError, ValueError) as error:
            # A missing optional browser binding or invalidated Live object leaves transport usable.
            self.pages.bind(("unavailable", self.pages.mode))
            page = dict(mode=self.pages.mode, generation=self.pages.generation,
                        title=self.pages.mode + " unavailable", footer=str(error)[:100])
        if mode == "Keys":
            page["routingNotice"] = self.keys_routing_notice
        state = dict(playing=bool(song.is_playing), tempo=float(song.tempo), selected=str(self.track.name)[:256],
                     generation=self.generation, volume=self.pages.format_value(volume), drums=self.drums,
                     page=page, timing=self.timing, scriptVersion=__version__)
        binding = (self.track, self.pages.generation, self.drum_controls.generation)
        try:
            binding_same = binding == self.listener_binding
        except (RuntimeError, TypeError):
            binding_same = False
        if self.listeners.rebind or not binding_same:
            try:
                self.listeners.bind(song, self.pages, self.drum_controls)
                self.listener_binding = binding
            except (AttributeError, IndexError, RuntimeError, TypeError, ValueError):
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
        if resync or state != self.previous:
            self.revision += 1
            if self.previous is None or resync or not session.incremental:
                session.reply("snapshot", revision=self.revision, **state)
            else:
                changes = {key: value for key, value in state.items() if value != self.previous[key]}
                session.reply("delta", base=self.revision-1, revision=self.revision, changes=changes)
            self.previous = state
        if session.incremental and meter and (resync or meter != self.last_meter):
            session.put_meter(*meter)
        self.last_meter = meter
