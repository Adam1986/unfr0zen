"""Validate the vendor snapshot without depending on Home Assistant."""
import json
import math
from datetime import datetime
from .const import FIELDS

def decode(raw):
    if not isinstance(raw, str) or len(raw) > 8192:
        return None
    try:
        data = json.loads(raw)
    except (ValueError, RecursionError):
        return None
    if not isinstance(data, dict):
        return None
    values = {}
    supported = data.get("supported")
    seen = {key for key, (_, _, _, optional) in FIELDS.items() if not optional}
    if isinstance(supported, list):
        seen.update(key for key in supported if isinstance(key, str) and key in FIELDS)
    for key, (_, _, kind, _) in FIELDS.items():
        value = data.get(key)
        if kind == "bool":
            valid = type(value) is bool
        elif kind == "text":
            valid = isinstance(value, str) and 0 < len(value) <= 128
        elif kind == "code":
            valid = type(value) is int and 0 <= value <= 0xFFFFFFFF
        elif kind == "timestamp":
            valid = False
            if isinstance(value, str):
                try:
                    parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
                    valid = parsed.tzinfo is not None
                except ValueError:
                    pass
        else:
            valid = type(value) in (int, float) and abs(value) <= 1000000 and math.isfinite(value)
        values[key] = value if valid else None
        if valid:
            seen.add(key)
    return values, seen
