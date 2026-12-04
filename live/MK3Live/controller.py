"""All Live object references belong to the control-surface thread."""
from collections import OrderedDict, deque
import queue
import time

from .drums import DrumControls
from .pages import Pages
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
        self.next_drums = 0
        self.track = None
        self.generation = 0
        self.touch = None
        self.touch_deadline = 0
        self.queue_wait_ms = deque(maxlen=512)

    def end_touch(self):
        previous, self.touch = self.touch, None
        if previous is not None:
            previous[1].end_gesture()

    def disconnect(self):
        try:
            self.end_touch()
        finally:
            self.pages.close()
            self.pages.mode = "Drum"
            self.session = None
            self.track = None
            self.results.clear()
            self.drum_controls = DrumControls()

    def bind(self, track):
        if track != self.track:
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
            self.next_drums = 0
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
            self.next_drums = 0
        self.bind(song.view.selected_track)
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
                session.closed.set()
                return
            if cid in self.results:
                session.reply("result", id=cid, ok=self.results[cid])
                continue
            if cid != self.last_id + 1:
                session.closed.set()
                return
            applied_start = time.monotonic_ns()
            try:
                ok = self.apply(cmd, song)
            except Exception:
                ok = False
            self.results[cid] = ok
            self.last_id = cid
            if len(self.results) > 128:
                self.results.popitem(last=False)
            session.reply("result", id=cid, ok=ok, arrivedNs=int(queued_at * 1e9), applyNs=applied_start,
                          finishNs=time.monotonic_ns(), depth=session.commands.qsize())
            changed = True
        now = time.monotonic()
        if changed or now >= self.next_state:
            self.next_state = now + 0.032
            if now >= self.next_drums:
                self.next_drums = now + 0.12
                try:
                    self.drums = self.drum_controls.snapshot(song)
                except (AttributeError, RuntimeError, ValueError):
                    # Live can invalidate track/device wrappers while a Set is changing.
                    self.drums = {"target": "", "status": "Drum routing unavailable", "pads": []}
            self.bind(song.view.selected_track)
            volume = self.track.mixer_device.volume
            try:
                page = self.pages.snapshot(song)
            except (AttributeError, RuntimeError, IndexError, ValueError) as error:
                # A missing optional browser binding or invalidated Live object leaves transport usable.
                self.pages.bind(("unavailable", self.pages.mode))
                page = dict(mode=self.pages.mode, generation=self.pages.generation,
                            title=self.pages.mode + " unavailable", footer=str(error)[:100])
            state = dict(playing=bool(song.is_playing), tempo=float(song.tempo), selected=str(self.track.name)[:256],
                         generation=self.generation, volume=str(volume.str_for_value(volume.value)), drums=self.drums,
                         page=page, timing=self.timing, scriptVersion=__version__)
            resync = session.resync.is_set()
            if resync:
                session.resync.clear()
            meter = None
            if session.incremental and page["mode"] == "Mixer":
                meter = (page["generation"], [row.pop("meter", 0) for row in page.get("rows", [])])
            if resync or state != self.previous:
                self.revision += 1
                if self.previous is None or resync or not session.incremental:
                    session.reply("snapshot", revision=self.revision, **state)
                else:
                    changes = {key: value for key, value in state.items() if value != self.previous[key]}
                    session.reply("delta", base=self.revision-1, revision=self.revision, changes=changes)
                self.previous = state
            if meter and (resync or meter != self.last_meter):
                session.put_meter(*meter)
            self.last_meter = meter
