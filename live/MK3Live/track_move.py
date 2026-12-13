"""Validate a single native Arrangement header move and verify the resulting object order."""
from .param_io import same


def prepare(song, index, delta):
    tracks = list(song.tracks)
    if type(index) is not int or not 0 <= index < len(tracks) or type(delta) is not int or delta not in (-1, 1):
        raise ValueError("Select a track to move")
    dest = index + delta
    if not 0 <= dest < len(tracks):
        raise ValueError("Already at the track boundary")
    if song.record_mode or song.session_record or song.is_playing:
        raise ValueError("Stop playback before moving tracks")
    if tracks != list(song.visible_tracks) or any(t.is_foldable or t.is_grouped for t in tracks):
        raise ValueError("Move supports ungrouped Sets only")
    selected = [t for t in [*tracks, *song.return_tracks, song.master_track] if t.is_part_of_selection]
    if len(selected) != 1 or not same(selected[0], tracks[index]) or not same(song.view.selected_track, tracks[index]):
        raise ValueError("Select just one Arrangement track")
    tracks[index], tracks[dest] = tracks[dest], tracks[index]
    return tracks


def verified(song, expected):
    current = list(song.tracks)
    return len(current) == len(expected) and all(same(a, b) for a, b in zip(current, expected))
