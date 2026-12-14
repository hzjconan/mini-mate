"""Flash v3 validation rules with numeric first-failure diagnostics."""
import json
import re
import replay as r

ERRORS = {1: "finish", 2: "json", 3: "fields", 4: "ids_type", 5: "action",
          6: "ids_format", 7: "range", 8: "duplicate", 9: "count"}


def classify(choice, shown):
    if choice.get("finish_reason") != "stop":
        return 1
    try:
        value = json.loads(choice["message"]["content"])
    except (KeyError, ValueError, TypeError):
        return 2
    if not isinstance(value, dict) or set(value) != {"action", "ids"}:
        return 3
    ids = value["ids"]
    if not isinstance(ids, str):
        return 4
    try:
        op = ["empty", "offer", "clarify"].index(value["action"])
    except ValueError:
        return 5
    if not re.fullmatch("0|[1-5](,[1-5]){0,2}", ids):
        return 6
    slots = [] if ids == "0" else list(map(int, ids.split(",")))
    if any(i > len(shown) for i in slots):
        return 7
    if len(set(slots)) != len(slots):
        return 8
    try:
        r.decode(shown, op, slots)
    except ValueError:
        return 9
    return dict(action=op, slots=slots)
