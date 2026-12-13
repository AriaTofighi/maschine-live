"""Ordered browser names and Pigments NKS slots shared with the build tools."""
import json
from pathlib import Path

_catalog = json.loads(Path(__file__).with_name("instruments.json").read_text(encoding="utf-8"))
SUPPORTED = dict(_catalog["synths"])
# Slots follow Device On. Voice Pan is exported but has no bank key.
PIGMENTS_NKS_SLOT_INDEX = {key: i for i, (_, _, key) in enumerate(_catalog["pigments"], 1) if key}
