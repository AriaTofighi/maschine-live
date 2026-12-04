"""Drive the production session worker and transport with an in-memory Live Song."""
from pathlib import Path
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

    def start_playing(self):
        self.is_playing = True

    def stop_playing(self):
        self.is_playing = False
        self.view.selected_track.name = "Stopped from MK3"


if __name__ == "__main__":
    connection = Connection(Path(sys.argv[1]), int(sys.argv[2]))
    connection.start()
    transport, song = Transport(), Song()
    if "--slow-command" in sys.argv:
        def slow_play():
            time.sleep(1.7)  # Longer than the former retry/disconnect deadline.
            song.is_playing = True
        song.start_playing = slow_play
    deadline = time.monotonic() + 8
    try:
        while time.monotonic() < deadline:
            transport.tick(connection.active, song)
            time.sleep(0.012)
            if song.view.selected_track.name == "Stopped from MK3":
                assert len(transport.queue_wait_ms) == 4 and min(transport.queue_wait_ms) >= 0
                time.sleep(0.1)
                break
        else:
            sys.exit("transport exchange timed out")
    finally:
        connection.stop()
