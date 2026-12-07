"""Record the installed Live build's timer behavior in Log.txt."""
from collections import deque
from pathlib import Path
import threading
import time

from .banks import find_pigments_in_rack, is_pigments_device
from .connection import Connection
from .controller import Transport

import Live
from _Framework.ControlSurface import ControlSurface


def timing_summary(samples):
    if not samples:
        return "n=0"
    ordered = sorted(samples)
    n = len(ordered)
    return "n=%d median=%.2f p95=%.2f max=%.2f" % (
        n, (ordered[(n - 1) // 2] + ordered[n // 2]) / 2,
        ordered[(95 * n + 99) // 100 - 1], ordered[-1])


class HardwareBench(ControlSurface):
    def __init__(self, c_instance):
        super().__init__(c_instance)
        self._bridge = Connection()
        self._transport = Transport(
            getattr(c_instance, "set_session_highlight", None),
            lambda: self.application().browser,
            self._library_config,
            application=self.application,
            log=self.log_message,
            defer_loads=True,
        )
        self._bridge.start()
        self._owner = threading.get_ident()
        self._previous = None
        self._intervals = deque(maxlen=512)
        self._tick_ms = deque(maxlen=512)
        self._timer = None
        self._wrong_thread = False
        self._logged_pigments = None
        try:
            self._timer = Live.Base.Timer(callback=self._sample, interval=4, repeat=True)
            self._timer.start()
            self.log_message("MK3Live bench started, requested interval 4 ms")
        except Exception as error:
            self.log_message("MK3Live timer unavailable: %r" % error)

    def _library_config(self):
        app = self.application()
        version = "%d.%d.%d" % (app.get_major_version(), app.get_minor_version(), app.get_bugfix_version())
        return Path.home() / "Library/Preferences/Ableton" / ("Live " + version) / "Library.cfg"

    def _sample(self):
        if threading.get_ident() != self._owner:
            self._wrong_thread = True
            return
        now = time.monotonic()
        if self._previous is not None:
            self._intervals.append((now - self._previous) * 1000)
        self._previous = now
        try:
            self._transport.tick(self._bridge.active, self.song())
        except Exception as error:
            session = self._bridge.active
            if session is not None:
                session.close()
            self.log_message("MK3Live tick error: %r" % error)
        finally:
            self._tick_ms.append((time.monotonic() - now) * 1000)

    def update_display(self):
        super().update_display()
        if self._wrong_thread:
            self.log_message("MK3Live timer ran off the control-surface thread; probe stopped")
            self._stop_timer()
            self._wrong_thread = False
        try:
            dev = self._transport.pages.device(self.song())
            pig = dev if is_pigments_device(dev) else find_pigments_in_rack(dev)
            if pig is not None:
                sig = (getattr(dev, "name", ""), len(getattr(pig, "parameters", ()) or ()))
                if sig != self._logged_pigments:
                    self._logged_pigments = sig
                    pinfo = [
                        "%s(en=%s)" % (getattr(p, "name", "?"), int(bool(getattr(p, "is_enabled", True))))
                        for p in list(getattr(pig, "parameters", ()) or ())[:10]
                    ]
                    self.log_message("MK3Live Pigments bound dev=%r total=%d first10=%s" % (sig[0], sig[1], ", ".join(pinfo)))
        except Exception:
            pass
        if len(self._intervals) >= 256:
            self._transport.timing = timing_summary(self._intervals)
            self.log_message(
                "MK3Live timer requested=4 ms, actual ms %s playing=%s | tick ms %s | command queue wait ms %s"
                % (timing_summary(self._intervals), self.song().is_playing,
                   timing_summary(self._tick_ms), timing_summary(self._transport.queue_wait_ms))
            )
            self._intervals.clear()
            self._tick_ms.clear()
            self._transport.queue_wait_ms.clear()

    def _stop_timer(self):
        if self._timer is not None:
            self._timer.stop()
            self._timer = None

    def disconnect(self):
        try:
            self._stop_timer()
            self._transport.disconnect()
        finally:
            self._bridge.stop()
            super().disconnect()
