"""Print only the active local Codex turn's effort. No network or writes."""
import json
import os
from datetime import datetime, timedelta, timezone
from pathlib import Path
from uuid import UUID


def session_path():
    thread = os.environ["CODEX_THREAD_ID"]
    uid = UUID(thread)
    if str(uid) != thread or uid.version != 7:
        return None
    # Rollout directories use local dates. Include adjacent days across time zones.
    created = datetime.fromtimestamp((uid.int >> 80) / 1000, timezone.utc)
    home = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")
    if not home.is_absolute():
        return None
    paths = []
    for offset in (0, -1, 1):
        day = (created + timedelta(days=offset)).strftime("%Y/%m/%d")
        paths.extend((home / "sessions" / day).glob(f"rollout-*-{thread}.jsonl"))
    if len(paths) == 1 and not paths[0].is_symlink() and paths[0].is_file():
        return paths[0]
    return None


def active_effort(path):
    with path.open("rb") as stream:
        meta = json.loads(stream.readline())
        if (meta["type"] != "session_meta" or
                meta["payload"]["id"] != os.environ["CODEX_THREAD_ID"]):
            return None
        # Bound work in long threads. Never interpret a torn tail as a live turn.
        end = stream.seek(0, os.SEEK_END)
        start = max(0, end - 4 * 1024 * 1024)
        stream.seek(start)
        if start:
            stream.readline()
        tail = stream.read()
    if not tail.endswith(b"\n"):
        return None
    context = None
    for line in reversed(tail.splitlines()):
        event = json.loads(line)
        if event["type"] == "turn_context" and context is None:
            context = event["payload"]
        if event["type"] != "event_msg":
            continue
        msg = event["payload"]
        if msg["type"] in ("task_complete", "turn_aborted", "turn_complete"):
            return None
        if msg["type"] == "task_started":
            if not context or not msg.get("turn_id") or msg["turn_id"] != context["turn_id"]:
                return None
            effort = context["effort"]
            if effort in ("none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"):
                return effort
            return None
    return None


if __name__ == "__main__":
    try:
        path = session_path()
        effort = active_effort(path) if path else None
    except (OSError, KeyError, TypeError, ValueError, OverflowError, RecursionError):
        effort = None
    print(effort or "unknown")
    raise SystemExit(0 if effort else 1)
