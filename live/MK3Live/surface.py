"""Run the Live bridge and publish timer statistics to the host."""
from collections import deque
import os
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
        # Report the actual Python bindings without touching content in the open Set.
        try:
            for module, names in (
                ("Track", "create_audio_clip duplicate_clip_to_arrangement take_lanes"),
                ("Clip", "crop automation_envelope create_automation_envelope split"),
                ("Song", "capture_and_insert_scene duplicate_scene duplicate_time is_cue_point_selected"),
                ("Conversions", "create_drum_rack_from_audio_clip sliced_simpler_to_drum_rack create_midi_track_with_simpler"),
                ("Sample", "move_slice insert_slice remove_slice"),
            ):
                namespace = getattr(Live, module, None)
                cls = getattr(namespace, module, namespace)
                self.log_message("MK3Live capabilities %s %s" % (module, " ".join(
                    "%s=%d" % (name, hasattr(cls, name)) for name in names.split())))
        except Exception as error:
            self.log_message("MK3Live capability check unavailable: %r" % error)
        try:
            from .api_inventory import save_inventory
            self.log_message("MK3Live API inventory " + save_inventory(Live, self.application()))
        except Exception as error:
            self.log_message("MK3Live API inventory unavailable: %r" % error)
        self._bridge.start()
        self._owner = threading.get_ident()
        self._previous = None
        self._intervals = deque(maxlen=512)
        self._tick_ms = deque(maxlen=512)
        self._timer = None
        self._wrong_thread = False
        self._verbose = os.getenv("MK3_LIVE_VERBOSE") == "1"
        self._logged_pigments = None
        try:
            self._timer = Live.Base.Timer(callback=self._sample, interval=4, repeat=True)
            self._timer.start()
            self.log_message("MK3Live timer started, requested interval 4 ms")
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
            self._bridge.tick(self._transport, self.song())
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
            self.log_message("MK3Live timer ran off the control-surface thread and was stopped")
            self._stop_timer()
            self._wrong_thread = False
        if len(self._intervals) < 256:
            return
        self._transport.timing = timing_summary(self._intervals)
        if self._verbose:
            self._log_diagnostics()
        self._intervals.clear()
        self._tick_ms.clear()
        self._transport.queue_wait_ms.clear()

    def _log_diagnostics(self):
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
        self.log_message(
            "MK3Live timer requested=4 ms, actual ms %s playing=%s | tick ms %s | command queue wait ms %s"
            % (self._transport.timing, self.song().is_playing,
               timing_summary(self._tick_ms), timing_summary(self._transport.queue_wait_ms))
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
