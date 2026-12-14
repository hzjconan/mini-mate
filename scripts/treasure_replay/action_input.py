"""Frozen inputs for the paired action experiment. No labels in model requests."""
import json
from answer_dev import ROOT, SYSTEM, cases, order, r

DIR = ROOT.parent / "quality_action"
RULES = (DIR / "rules.txt").read_text().strip()
JUDGE = (ROOT.parent / "judge_da" / "prompt.txt").read_text()


def first(i, turn):
    return (order(1).index(i) + turn - 1) % 2


def pool(body):
    data = json.loads(body)
    return dict(query=data["用户原话"], candidates={
        str(j): doc for j, doc in enumerate(data["共同记忆"], 1)})


def system(body, action, slots):
    r.decode(list(pool(body)["candidates"]), action, slots)
    ids = ",".join(map(str, slots)) or "0"
    return SYSTEM + "\n\n" + RULES.format(action=["empty", "offer", "clarify"][action], ids=ids)
