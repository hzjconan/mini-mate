"""Numeric shape of rejected ids. No raw fields, no recovery or change to scoring."""
import json
import re

SHAPES = ["unclassified", "number_zero", "number_other", "array_empty", "array_nonempty",
          "null", "boolean", "object", "empty_string", "whitespace", "other_string"]


def detail(choice, code):
    if code not in (4, 6, 7, 8, 9):
        return [-1, 0]
    value = json.loads(choice["message"]["content"])
    actions = ["empty", "offer", "clarify"]
    action = actions.index(value["action"]) if value["action"] in actions else -1
    ids = value["ids"]
    if type(ids) in (int, float):
        shape = 1 if ids == 0 else 2
    elif isinstance(ids, list):
        shape = 4 if ids else 3
    elif isinstance(ids, str):
        shape = 8 if not ids else 9 if re.search(r"\s", ids) else 10
    else:
        shape = 5 if ids is None else 6 if isinstance(ids, bool) else 7
    return [action, shape]
