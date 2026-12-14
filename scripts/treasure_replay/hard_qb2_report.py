"""Offline hard-v1 Q-B2 scoring. The arm index is local to each single-model run."""
from collections import Counter
import json
from replay import GROUPS, percentiles
import hard_report as h
import hard_qa2_report as qa2
import hard_qa3_report as qa3

ROOT = h.ROOT.parent / "hard_qb2"
FROZEN = "42bb5c90be74eacd0fde601256484c4293c742766816462e3e8b30f5e76117b4"
DIGEST = "8fc33f5623fed61cde0045b1249c2e5729bbf24591f5f3f9d00ba1d23dce8175"


def check(plan):
    prior = json.loads((qa2.ROOT / "plan.json").read_text())
    h.require(plan == dict(prior, thinking=[True], scope="hard-v1, fixed pools, Qwen4 35B v3 on"),
              "changed controls")
    h.require((ROOT / "schema.json").read_bytes() == (qa2.ROOT / "schema.json").read_bytes(),
              "schema mismatch")


def clean(row):
    data = row.copy()
    if data.get("error") != 10:
        h.require(type(data.pop("seen")) is bool, "reasoning stream flag")
    return data


def evaluate(rows, turn, jobs, plan, previous):
    stats, selected = h.summarize([clean(v) for v in rows], turn, jobs, plan["minimum"])
    stats["stream_seen"] = sum(v.get("seen", False) for v in rows)
    stats["confirmed"] = sum(v.get("seen", False) or (v.get("reasoning") or 0) > 0 for v in rows)
    outside = Counter(("empty", "offer", "clarify")[selected[i][0]] if i in selected
                      else "failure" for i, g, _, _ in jobs if g == 3)
    result = dict(on=stats, outside=outside, off=previous["baseline"], max=previous["trial"])
    result["by_group"] = {}
    for index, name in enumerate(GROUPS):
        group = [v for v, job in zip(rows, jobs) if job[1] == index]
        reasoning = [v["reasoning"] for v in group if v.get("reasoning") is not None]
        result["by_group"][name] = dict(n=len(group), ms=percentiles([v["ms"] for v in group]),
                                        reasoning=sum(reasoning), measured=len(reasoning),
                                        over_3s=sum(v["ms"] > 3000 for v in group))
    misses = set(stats["misses"])
    for name in ("off", "max"):
        old = set(result[name]["misses"])
        result["gain_" + name] = sorted(old - misses)
        result["loss_" + name] = sorted(misses - old)
    return result, selected


def report():
    previous = qa3.report()
    h.verify(ROOT, "frozen.sha256", FROZEN)
    h.verify(ROOT, "archive.sha256", DIGEST)
    plan = json.loads((ROOT / "plan.json").read_text())
    check(plan)
    jobs = h.hard.jobs()
    rounds, picks = [], []
    for turn, old in enumerate(previous["rounds"], 1):
        rows = [json.loads(line) for line in (ROOT / f"run{turn}.jsonl").read_text().splitlines()]
        result, choices = evaluate(rows, turn, jobs, plan, old)
        rounds.append(result)
        picks.append(choices)
    common = picks[0].keys() & picks[1].keys()
    repeated = set.intersection(*(set(pair["on"]["misses"]) for pair in rounds))
    return dict(rounds=rounds, common=len(common), same=sum(picks[0][i] == picks[1][i] for i in common),
                repeat_miss=sorted(repeated))


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
