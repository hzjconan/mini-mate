"""D-C numeric diagnostics and mapping. No user text or retrieval scores."""
import json
import re
import replay as r

ERRORS = {1: "finish", 2: "json", 3: "fields", 4: "ids_type", 5: "intent",
          6: "ids_format", 7: "range", 8: "duplicate", 9: "count"}


def decide(intent, slots, shown):
    r.require(intent in ("recall", "open"), "intent")
    action = 0 if not slots else 2 if intent == "recall" and len(slots) > 1 else 1
    r.decode(shown, action, slots)
    return action


def classify(choice, shown):
    if choice.get("finish_reason") != "stop":
        return 1
    try:
        v = json.loads(choice["message"]["content"])
    except (KeyError, ValueError, TypeError):
        return 2
    if not isinstance(v, dict) or set(v) != {"intent", "ids"}:
        return 3
    ids, intent = v["ids"], v["intent"]
    if not isinstance(ids, str):
        return 4
    if intent not in ("recall", "open"):
        return 5
    if not re.fullmatch("0|[1-5](,[1-5]){0,2}", ids):
        return 6
    slots = [] if ids == "0" else list(map(int, ids.split(",")))
    if any(i > len(shown) for i in slots):
        return 7
    if len(set(slots)) != len(slots):
        return 8
    try:
        action = decide(intent, slots, shown)
    except ValueError:
        return 9
    return dict(intent=intent, slots=slots, action=action)
