"""Record the installed Live build's timer behavior in Log.txt."""
from collections import deque
import threading
import time

from .connection import Connection
from .controller import Transport

import Live
from _Framework.ControlSurface import ControlSurface


class HardwareBench(ControlSurface):
    def __init__(self, c_instance):
        super().__init__(c_instance)
        self._bridge = Connection()
        self._transport = Transport()
        self._bridge.start()
        self._owner = threading.get_ident()
        self._previous = None
        self._intervals = deque(maxlen=512)
        self._timer = None
        self._wrong_thread = False
        try:
            self._timer = Live.Base.Timer(callback=self._sample, interval=12, repeat=True)
            self._timer.start()
            self.log_message("MK3Live bench started, requested interval 12 ms")
        except Exception as error:
            self.log_message("MK3Live timer unavailable: %r" % error)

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
                session.closed.set()
            self.log_message("MK3Live tick error: %r" % error)

    def update_display(self):
        super().update_display()
        if self._wrong_thread:
            self.log_message("MK3Live timer ran off the control-surface thread; probe stopped")
            self._stop_timer()
            self._wrong_thread = False
        if len(self._intervals) >= 256:
            sample = sorted(self._intervals)
            self._intervals.clear()
            self.log_message(
                "MK3Live timer ms n=%d median=%.2f p95=%.2f max=%.2f playing=%s"
                % (len(sample), sample[len(sample) // 2],
                   sample[(95 * len(sample) + 99) // 100 - 1], sample[-1], self.song().is_playing)
            )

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
