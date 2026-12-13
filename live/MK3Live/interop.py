"""Live objects may go stale between callbacks. Keep access and undo guards in one place."""
from contextlib import contextmanager

LIVE_ERRORS = (AttributeError, RuntimeError, TypeError, ValueError, IndexError)


class EditUnavailable(Exception):
    """An unmet edit prerequisite with a cue suitable for the displays."""


def same(a, b):
    """Live wrappers compare by the object they stand for; a deleted one raises instead of answering."""
    if a is None or b is None:
        return a is b
    try:
        return a is b or bool(a == b)
    except LIVE_ERRORS:
        return False


def name_of(obj, limit=64):
    try:
        return str(getattr(obj, "name", "") or "")[:limit]
    except LIVE_ERRORS:
        return ""


def owner_track(obj, song):
    """Walk canonical_parent up from a device/pad/chain to find its owning Track."""
    try:
        tracks = list(getattr(song, "tracks", ()) or ()) + list(getattr(song, "return_tracks", ()) or ())
        master = getattr(song, "master_track", None)
        if master is not None:
            tracks.append(master)
        node = obj
        for _ in range(8):
            if node is None:
                break
            for track in tracks:
                if same(track, node):
                    return track
            node = getattr(node, "canonical_parent", None)
    except LIVE_ERRORS:
        pass
    return None


@contextmanager
def undo_step(song, enabled=True):
    """Yield whether an undo group was opened, so rollback never undoes an unrelated edit."""
    begin = getattr(song, "begin_undo_step", None) if enabled else None
    end = getattr(song, "end_undo_step", None) if enabled else None
    if not (callable(begin) and callable(end)):
        yield False
        return
    begin()
    try:
        yield True
    finally:
        end()
