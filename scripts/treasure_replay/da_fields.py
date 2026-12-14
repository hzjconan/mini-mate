"""Numeric subcodes for the existing fields error. Never retain generated keys."""
import json

FIELDS = {1: "non_object", 2: "empty_object", 3: "missing_ids", 4: "missing_action",
          5: "extra_only", 6: "missing_and_extra"}


def field_code(content):
    obj = json.loads(content)
    if not isinstance(obj, dict):
        return 1
    if not obj:
        return 2
    expected = {"action", "ids"}
    if set(obj) - expected:
        return 5 if expected.issubset(obj) else 6
    if len(obj) == 1:
        return 3 if "action" in obj else 4
    raise ValueError("expected rejected fields")
