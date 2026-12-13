"""Read Python binding metadata once per Live startup, never Set contents."""
import json
from pathlib import Path
import tempfile
from types import ModuleType


def describe(cls):
    # Use class dictionaries so even a property that needs an open clip is safe.
    members = {}
    for base in cls.__mro__:
        for name, value in vars(base).items():
            if name.startswith("_") or name in members:
                continue
            if isinstance(value, type):
                kind = "class"
            elif isinstance(value, property):
                kind = "property"
            elif callable(value) or isinstance(value, (staticmethod, classmethod)):
                kind = "method"
            elif hasattr(type(value), "__get__"):
                kind = "descriptor"
            else:
                kind = "constant"
            entry = {"kind": kind}
            if kind == "property":
                entry["setter"] = value.fset is not None
            if kind in ("method", "property", "descriptor"):
                doc = getattr(value, "__doc__", None)
                if isinstance(doc, str) and doc.strip():
                    entry["doc"] = doc.strip()
            members[name] = entry
    return members


def inventory(live, version):
    classes = {}
    errors = {}

    def visit(path, cls, ancestors):
        if cls in ancestors:
            return
        try:
            members = describe(cls)
            classes[path] = members
            for name, value in vars(cls).items():
                if name in members and isinstance(value, type):
                    visit(path + "." + name, value, ancestors + (cls,))
        except Exception as error:
            errors[path] = type(error).__name__

    for module, namespace in vars(live).items():
        if module.startswith("_"):
            continue
        if isinstance(namespace, type):
            visit(module, namespace, ())
        elif isinstance(namespace, ModuleType):
            for name, cls in vars(namespace).items():
                if not name.startswith("_") and isinstance(cls, type):
                    visit(module + "." + name, cls, ())
    return dict(schema=1, version=version, classes=classes, errors=errors)


def save_inventory(live, app):
    version = "%d.%d.%d" % (app.get_major_version(), app.get_minor_version(), app.get_bugfix_version())
    data = inventory(live, version)
    folder = Path.home() / "Library/Application Support/MK3Live"
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    path = folder / ("live-api-%s.json" % version)
    with tempfile.NamedTemporaryFile(dir=folder, delete=False) as output:
        temp = Path(output.name)
        try:
            output.write(json.dumps(data, sort_keys=True, indent=2).encode())
            output.flush()
            temp.replace(path)
        finally:
            temp.unlink(missing_ok=True)
    return "%s · %d classes · %d errors" % (path.name, len(data["classes"]), len(data["errors"]))
