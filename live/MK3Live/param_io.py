"""Reading and writing device parameters by index, shared by the Pigments and native synth editors.

Every Live object here can be invalidated between two calls (a device deleted or replaced in place, see c2bbcd9),
so comparisons and reads tolerate a stale object instead of raising into the session.
"""
import math

from .devices import LIVE_ERRORS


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


def is_number(value):
    return not isinstance(value, bool) and isinstance(value, (int, float)) and math.isfinite(value)


def norm_of(param):
    """The parameter's value as 0...1 of its range."""
    try:
        lo, hi, value = float(param.min), float(param.max), float(param.value)
    except LIVE_ERRORS:
        return 0.0
    if hi <= lo:
        return 0.0
    return max(0.0, min(1.0, (value - lo) / (hi - lo)))


def raw_of(param):
    try:
        return float(param.value)
    except LIVE_ERRORS:
        return 0.0


def text_of(param, limit=24):
    """Live's own text for the parameter's current value ("1.20 kHz", "Saw")."""
    try:
        return str(param.str_for_value(param.value))[:limit]
    except LIVE_ERRORS:
        try:
            return str(param)[:limit]
        except LIVE_ERRORS:
            return ""


def write(params, values, raw=False, first=1):
    """Write `[[index, value], ...]`; values are 0...1 of each range, or Live's own units with `raw`.

    Indices below `first` (Device On, which has its own command) and parameters Live won't let a script move
    (`is_enabled` false: mapped to a Macro, automated in Session) are skipped. Returns how many were written.
    """
    applied = 0
    for entry in values:
        if not isinstance(entry, (list, tuple)) or len(entry) != 2:
            continue
        index, value = entry
        if type(index) is not int or not first <= index < len(params) or not is_number(value):
            continue
        param = params[index]
        try:
            if not getattr(param, "is_enabled", True):
                continue
            lo, hi = float(param.min), float(param.max)
            target = float(value) if raw else lo + max(0.0, min(1.0, float(value))) * (hi - lo)
            target = max(lo, min(hi, target))
            param.value = float(round(target)) if getattr(param, "is_quantized", False) else target
            applied += 1
        except LIVE_ERRORS:
            continue
    return applied


def grouped(song, work, enabled=True):
    """Run `work()` as one Live Undo step when `enabled` and the Song offers it."""
    begin = getattr(song, "begin_undo_step", None) if enabled else None
    end = getattr(song, "end_undo_step", None) if enabled else None
    if not (callable(begin) and callable(end)):
        return work()
    begin()
    try:
        return work()
    finally:
        end()
