#!/usr/bin/env python3
"""Extract Live's own parameter names and Push banks for the native synths, without Live running.

Live ships them as Python 3.11 bytecode in its MIDI Remote Scripts: `_Generic/device_parameters` names every
parameter of every native device, and `ableton/v3/control_surface/default_bank_definitions` holds Ableton's banks.
This reads those `.pyc` files with a small marshal reader and a stack evaluator that only understands constant
module and class bodies, and writes `mac/NativeSynthKit/Resources/live-params.json`.

    python3 -I scripts/extract-live-device-params.py ["/Applications/Ableton Live 12 Suite.app"]
"""
import json
import struct
import plistlib
import sys
from pathlib import Path

SYNTHS = ["InstrumentVector", "Drift", "InstrumentMeld", "Operator", "UltraAnalog", "Collision", "StringStudio",
          "LoungeLizard", "OriginalSimpler", "DrumCell"]


class Code:
    pass


class Reader:
    def __init__(self, data):
        self.d = data
        self.i = 0
        self.refs = []

    def byte(self):
        b = self.d[self.i]
        self.i += 1
        return b

    def long(self):
        v = struct.unpack_from("<i", self.d, self.i)[0]
        self.i += 4
        return v

    def obj(self):
        code = self.byte()
        flag = code & 0x80
        t = chr(code & 0x7F)
        idx = None
        if flag:
            idx = len(self.refs)
            self.refs.append(None)
        v = self._obj(t)
        if flag:
            self.refs[idx] = v
        return v

    def _obj(self, t):
        if t == "0":
            return None
        if t == "N":
            return None
        if t == "F":
            return False
        if t == "T":
            return True
        if t == ".":
            return Ellipsis
        if t == "S":
            return StopIteration
        if t == "i":
            return self.long()
        if t == "l":
            n = self.long()
            digits = [struct.unpack_from("<H", self.d, self.i + 2 * k)[0] for k in range(abs(n))]
            self.i += 2 * abs(n)
            v = 0
            for k, dg in enumerate(digits):
                v |= dg << (15 * k)
            return -v if n < 0 else v
        if t == "g":
            v = struct.unpack_from("<d", self.d, self.i)[0]
            self.i += 8
            return v
        if t in "sxyzaAuUtT":
            pass
        if t == "s":
            n = self.long()
            v = self.d[self.i:self.i + n]
            self.i += n
            return v
        if t in ("u", "t", "a", "A"):
            n = self.long()
            v = self.d[self.i:self.i + n].decode("utf-8", "surrogatepass")
            self.i += n
            return v
        if t in ("z", "Z"):
            n = self.byte()
            v = self.d[self.i:self.i + n].decode("latin-1")
            self.i += n
            return v
        if t == ")":
            n = self.byte()
            return tuple(self.obj() for _ in range(n))
        if t == "(":
            n = self.long()
            return tuple(self.obj() for _ in range(n))
        if t == "[":
            n = self.long()
            return [self.obj() for _ in range(n)]
        if t == "{":
            out = {}
            while True:
                k = self.obj()
                if k is None and self.d[self.i - 1] == ord("0"):
                    break
                out[k] = self.obj()
            return out
        if t in ("<", ">"):
            n = self.long()
            return frozenset(self.obj() for _ in range(n))
        if t == "r":
            n = self.long()
            return self.refs[n]
        if t == "c":
            c = Code()
            c.argcount = self.long()
            c.posonly = self.long()
            c.kwonly = self.long()
            c.stacksize = self.long()
            c.flags = self.long()
            c.code = self.obj()
            c.consts = self.obj()
            c.names = self.obj()
            c.localsplusnames = self.obj()
            c.localspluskinds = self.obj()
            c.filename = self.obj()
            c.name = self.obj()
            c.qualname = self.obj()
            c.firstlineno = self.long()
            c.linetable = self.obj()
            c.exceptiontable = self.obj()
            return c
        raise ValueError("unknown type %r at %d" % (t, self.i))


# 3.11 opcodes we need
CACHES = {}  # opcode -> number of inline cache entries (3.11)
for name, op, n in [("BINARY_SUBSCR", 25, 4), ("STORE_SUBSCR", 60, 1), ("UNPACK_SEQUENCE", 92, 1), ("STORE_ATTR", 95, 4),
                    ("LOAD_ATTR", 106, 4), ("COMPARE_OP", 107, 2), ("LOAD_GLOBAL", 116, 5), ("BINARY_OP", 122, 1),
                    ("LOAD_METHOD", 160, 10), ("PRECALL", 166, 1), ("CALL", 171, 4)]:
    CACHES[op] = n


class Func:
    def __init__(self, code):
        self.code = code
    def __repr__(self):
        return "<fn>"


class Ns(dict):
    def __getattr__(self, k):
        return self.get(k, "<%s>" % k)


def build_class(fn, name, *bases, **kw):
    env = run(fn.code, {}) if isinstance(fn, Func) else {}
    return Ns({k: v for k, v in env.items() if not k.startswith("__")})


class Stub:
    def __init__(self, name):
        self.name = name

    def __call__(self, *a, **k):
        if self.name.endswith("IndexedDict") or self.name.endswith("dict"):
            if a and isinstance(a[0], (tuple, list)):
                return dict(a[0])
            if a and isinstance(a[0], dict):
                return dict(a[0])
            return dict(**k)
        return ("CALL", self.name, a, k)

    def __getattr__(self, attr):
        return Stub(self.name + "." + attr)

    def __repr__(self):
        return "<%s>" % self.name


def run(code, env):
    stack = []
    b = code.code
    i = 0
    ext = 0
    kwnames = None
    while i < len(b):
        op, arg = b[i], b[i + 1] | ext
        i += 2
        ext = 0
        if op == 144:  # EXTENDED_ARG
            ext = arg << 8
            continue
        i += 2 * CACHES.get(op, 0)
        if op in (0, 151, 9):  # CACHE, RESUME, NOP
            continue
        if op == 100:
            stack.append(code.consts[arg])
        elif op == 101:  # LOAD_NAME
            n = code.names[arg]
            stack.append(env.get(n, Stub(n)))
        elif op == 116:  # LOAD_GLOBAL
            n = code.names[arg >> 1]
            if arg & 1:
                stack.append(None)
            stack.append(env.get(n, Stub(n)))
        elif op == 90:  # STORE_NAME
            env[code.names[arg]] = stack.pop()
        elif op == 2:  # PUSH_NULL
            stack.append(None)
        elif op == 1:  # POP_TOP
            stack.pop()
        elif op == 102:  # BUILD_TUPLE
            items = stack[len(stack) - arg:] if arg else []
            del stack[len(stack) - arg:]
            stack.append(tuple(items))
        elif op == 103:  # BUILD_LIST
            items = stack[len(stack) - arg:] if arg else []
            del stack[len(stack) - arg:]
            stack.append(list(items))
        elif op == 162:  # LIST_EXTEND
            seq = stack.pop()
            stack[-arg].extend(seq)
        elif op == 105:  # BUILD_MAP
            items = stack[len(stack) - 2 * arg:] if arg else []
            del stack[len(stack) - 2 * arg:]
            stack.append({items[k]: items[k + 1] for k in range(0, len(items), 2)})
        elif op == 156:  # BUILD_CONST_KEY_MAP
            keys = stack.pop()
            vals = stack[len(stack) - arg:]
            del stack[len(stack) - arg:]
            stack.append(dict(zip(keys, vals)))
        elif op == 165:  # DICT_UPDATE
            m = stack.pop()
            try:
                stack[-arg].update(m)
            except Exception:
                pass
        elif op == 108:  # IMPORT_NAME
            stack.pop(); stack.pop()
            stack.append(Stub(code.names[arg]))
        elif op == 109:  # IMPORT_FROM
            stack.append(Stub(code.names[arg]))
        elif op == 84:  # IMPORT_STAR
            stack.pop()
        elif op in (106,):  # LOAD_ATTR
            o = stack.pop()
            stack.append(getattr(o, code.names[arg]) if isinstance(o, Stub) else Stub(code.names[arg]))
        elif op == 160:  # LOAD_METHOD
            o = stack.pop()
            stack.append(None)
            stack.append(getattr(o, code.names[arg]) if isinstance(o, Stub) else Stub(code.names[arg]))
        elif op == 172:  # KW_NAMES
            kwnames = code.consts[arg]
        elif op == 166:  # PRECALL
            pass
        elif op == 171:  # CALL
            args = stack[len(stack) - arg:] if arg else []
            del stack[len(stack) - arg:]
            fn = stack.pop()
            maybe_self = stack.pop() if stack else None
            if maybe_self is not None and not callable(fn):
                fn, maybe_self = maybe_self, fn
            kw = {}
            if kwnames:
                kw = dict(zip(kwnames, args[-len(kwnames):]))
                args = args[:-len(kwnames)]
                kwnames = None
            if maybe_self is not None:
                args = [maybe_self] + list(args)
            try:
                stack.append(fn(*args, **kw) if callable(fn) else ("CALL", fn, args, kw))
            except Exception as err:
                stack.append(("ERR", repr(err)))
        elif op == 132:  # MAKE_FUNCTION
            fcode = stack.pop()
            if arg & 8: stack.pop()
            if arg & 4: stack.pop()
            if arg & 2: stack.pop()
            if arg & 1: stack.pop()
            stack.append(Func(fcode))
        elif op == 71:  # LOAD_BUILD_CLASS
            stack.append(build_class)
        elif op == 83:  # RETURN_VALUE
            return env
        elif op == 25:  # BINARY_SUBSCR
            k = stack.pop(); o = stack.pop()
            try:
                stack.append(o[k])
            except Exception:
                stack.append(Stub("subscr"))
        elif op == 60:  # STORE_SUBSCR
            k = stack.pop(); o = stack.pop(); v = stack.pop()
            try:
                o[k] = v
            except Exception:
                pass
        elif op == 4:  # DUP_TOP? (3.11: COPY is 120)
            stack.append(stack[-1])
        elif op == 120:  # COPY
            stack.append(stack[-arg])
        elif op == 99:  # SWAP
            stack[-1], stack[-arg] = stack[-arg], stack[-1]
        elif op == 95:  # STORE_ATTR
            stack.pop(); stack.pop()
        elif op == 122:  # BINARY_OP
            r = stack.pop(); l = stack.pop()
            try:
                stack.append(l + r if arg in (0, 13) else l | r if arg in (7, 20) else Stub("binop"))
            except Exception:
                stack.append(Stub("binop"))
        else:
            # unknown: give up on this statement
            pass  # Opcodes a constant body never needs (closures, annotations) are skipped.
            continue
    return env


def load(path):
    data = open(path, "rb").read()
    return Reader(data[16:]).obj()


def to_json(v):
    if isinstance(v, dict):
        return {str(k): to_json(x) for k, x in v.items()}
    if isinstance(v, (list, tuple)):
        return [to_json(x) for x in v]
    if isinstance(v, (str, int, float, bool)) or v is None:
        return v
    return repr(v)


def _resolve(names, value):
    """`<Drift.lp_freq>` -> "LP Freq"; `else_use(x)` / `has_value(x)` wrappers -> x."""
    if isinstance(value, (list, tuple)) and value and value[0] == "CALL":
        args = value[2] if len(value) > 2 else ()
        inner = next((a for a in args if isinstance(a, str) and a.startswith("<")), None)
        return _resolve(names, inner) if inner else None
    if isinstance(value, str) and value.startswith("<") and "." in value:
        cls, key = value.strip("<>").split(".", 1)
        return names.get(cls, {}).get(key)
    return value or None


def main():
    app = Path(sys.argv[1] if len(sys.argv) > 1 else "/Applications/Ableton Live 12 Suite.app")
    scripts = app / "Contents/App-Resources/MIDI Remote Scripts"
    version = plistlib.loads((app / "Contents/Info.plist").read_bytes()).get("CFBundleShortVersionString", "")
    names = {k: dict(v) for k, v in run(load(scripts / "_Generic/device_parameters.pyc"), {}).items() if isinstance(v, dict)}
    # Keys and values are evaluator stubs until they're rendered: compare them as text.
    banks = to_json(run(load(scripts / "ableton/v3/control_surface/default_bank_definitions.pyc"), {}).get("BANK_DEFINITIONS", {}))
    out = {"liveVersion": version.split(" ")[0], "devices": {}}
    for cls in SYNTHS:
        ordered = [v for v in names.get(cls, {}).values() if isinstance(v, str)]
        device_banks = []
        for title, bank in (banks.get(cls) or {}).items():
            params = bank.get("<BANK_PARAMETERS_KEY>", []) if isinstance(bank, dict) else bank
            title = "Main" if "MAIN" in str(title) else str(title)
            device_banks.append({"title": title, "params": [_resolve(names, p) for p in params]})
        out["devices"][cls] = {"names": list(dict.fromkeys(ordered)), "banks": device_banks}
    target = Path(__file__).resolve().parents[1] / "mac/NativeSynthKit/Resources/live-params.json"
    target.write_text(json.dumps(out, indent=1, ensure_ascii=False) + "\n")
    print("Wrote %s (Live %s)" % (target, out["liveVersion"]))


if __name__ == "__main__":
    main()
