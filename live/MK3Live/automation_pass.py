"""Drive one continuous parameter during an already armed Arrangement take."""
from .interop import EditUnavailable, LIVE_ERRORS, same


def ready(song, track, param):
    if getattr(song, "is_counting_in", False):
        return "Wait for the count-in to finish"
    if not (song.is_playing and song.record_mode and song.session_automation_record):
        return "Start Arrangement recording with AUTO armed"
    if getattr(song, "session_record", False):
        return "Wait for Arrangement recording"
    if not same(track, song.view.selected_track) or getattr(track, "back_to_arranger", False):
        return "Select the recording Arrangement track"
    if param is None or not param.is_enabled or getattr(param, "is_quantized", False):
        return "Touch a continuous parameter first"
    owner = param
    for _ in range(32):
        owner = getattr(owner, "canonical_parent", None)
        if owner is None:
            break
        if same(owner, track):
            return None
    return "Touch a parameter on this track"


class AutomationPass:
    def __init__(self, song, param, events, flat):
        self.track = song.view.selected_track
        self.param = param
        reason = ready(song, self.track, param)
        if reason:
            raise EditUnavailable(reason)
        self.start = self.previous = float(song.current_song_time)
        self.length = events.duration / 4
        self.a = events.a
        self.b = self.a if flat else events.b
        self.count = events.count
        self.step = -1
        if song.loop and self.start + self.length > song.loop_start + song.loop_length:
            raise EditUnavailable("Pass would cross loop end")
        if getattr(song, "punch_in", False) and self.start < song.loop_start:
            raise EditUnavailable("Wait for punch-in")
        if getattr(song, "punch_out", False) and self.start + self.length > song.loop_start + song.loop_length:
            raise EditUnavailable("Pass would cross punch-out")
        param.begin_gesture()
        try:
            self.write(0)
        except Exception:
            self.close()
            raise

    def write(self, step):
        if step != self.step:
            self.step = step
            value = self.a + (self.b - self.a) * step / (self.count - 1)
            self.param.value = self.param.min + value * (self.param.max - self.param.min)

    def advance(self, song):
        now = float(song.current_song_time)
        if now < self.previous or now - self.previous > 0.5 or ready(song, self.track, self.param):
            return False
        self.previous = now
        fraction = (now - self.start) / self.length
        if fraction >= 1:
            if fraction < 1 + 0.125 / self.length:
                self.write(self.count - 1)
            return False
        self.write(min(int(fraction * self.count), self.count - 1))
        return True

    def close(self):
        try:
            self.param.end_gesture()
        except LIVE_ERRORS:
            pass
