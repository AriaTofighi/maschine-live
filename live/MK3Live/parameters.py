"""Shared parameter display and touch lifecycle for page and sound knobs."""
import time

from .interop import name_of, LIVE_ERRORS
from .banks import param_bipolar, param_norm


def name(obj):
    return name_of(obj, 48)


def nudge(param, steps, fine=False):
    if param is None or not getattr(param, "is_enabled", True) or type(steps) is not int or abs(steps) > 1024:
        return False
    unit = 1 if getattr(param, "is_quantized", False) else (param.max - param.min) / (1270 if fine else 127)
    param.value = max(param.min, min(param.max, param.value + steps * unit))
    return True


def parameter_row(param, format_fn):
    if param is None:
        return dict(label="", value="", norm=0.0, bipolar=False, quantized=False, disabled=True)
    enabled = bool(getattr(param, "is_enabled", True))
    return dict(
        automation=int(getattr(param, "automation_state", 0) or 0), label=name(param),
        value=format_fn(param)[:32] if enabled else "Disabled",
        norm=round(param_norm(param), 4),
        bipolar=param_bipolar(param),
        quantized=bool(getattr(param, "is_quantized", False)),
        disabled=not enabled,
    )


class ParameterGestures:
    def __init__(self):
        self.gestures = {}
        self.last_param = None

    def end(self, index):
        touch = self.gestures.pop(index, None)
        if touch and touch[1] is not None:
            try:
                touch[1].end_gesture()
            except LIVE_ERRORS:
                pass   # Live can delete the device while the encoder is touched.

    def expire(self):
        if not self.gestures:
            return
        now = time.monotonic()
        for index, (_, _, deadline) in list(self.gestures.items()):
            if now >= deadline:
                self.end(index)

    def adjust(self, cmd, index, param, step, *, immediate=False):
        action = cmd["action"].partition(".")[2]
        token = cmd.get("gesture")
        touch = self.gestures.get(index)
        if immediate:
            action = {"begin": "touch", "end": "release"}.get(action, action)
        if action == "touch" and token:
            self.end(index)
            if immediate and param is not None:
                param.begin_gesture()
            self.gestures[index] = (token, param if immediate else None, time.monotonic() + 0.75)
            if param is not None:
                self.last_param = (param, time.monotonic())
            return True
        if token and (not touch or touch[0] != token):
            return False
        if action == "release" and token:
            self.end(index)
            return True
        if action == "held" and token:
            self.gestures[index] = (token, touch[1], time.monotonic() + 0.75)
            return True
        if action == "nudge" and param is not None and getattr(param, "is_enabled", True):
            if type(step) is not int or abs(step) > 1024:
                return False
            if touch and token and touch[1] is None:
                param.begin_gesture()
            if touch and token:
                self.gestures[index] = (token, touch[1] if touch[1] is not None else param, time.monotonic() + 0.75)
            self.last_param = (param, time.monotonic())
            return nudge(param, step, cmd.get("fine") is True)
        return False
