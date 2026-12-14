"""Offline paired hard-v1 results. Q-A1 against the frozen DeepSeek A baseline."""
from collections import Counter
import json
import hard_report as h

ROOT = h.ROOT.parent / "hard_qa1"
FROZEN = "78bb7fd9d7487eb2720717f592a794e98d98c256a182ce55ba9aaf7678965f4a"
DIGEST = "9b6329c8d0b2b11a41953961dcedf61ea961d0f52758ff7536aa1f5a2bef696e"


def check(plan):
    reference = json.loads((h.ROOT / "plan.json").read_text())
    expected = dict(reference, models=["qwen3.8-flash"], prompts=["data/v3.txt"],
                    formats=["decision_c2"], scope="hard-v1, fixed pools, Qwen3.8 Flash v3 off")
    h.require(plan == expected, "changed controls")


def report():
    original = h.report()
    h.verify(ROOT, "frozen.sha256", FROZEN)
    h.verify(ROOT, "archive.sha256", DIGEST)
    plan = json.loads((ROOT / "plan.json").read_text())
    check(plan)
    return compare(original, ROOT, plan)


def compare(original, root, plan):
    jobs = h.hard.jobs()
    rounds, picks = [], []
    for turn, baseline in enumerate(original["rounds"], 1):
        lines = (root / f"run{turn}.jsonl").read_text().splitlines()
        rows = [json.loads(line) for line in lines]
        trial, selected = h.summarize(rows, turn, jobs, plan["minimum"])
        outside = Counter(("empty", "offer", "clarify")[selected[i][0]] if i in selected
                          else "failure" for i, g, _, _ in jobs if g == 3)
        a, b = set(baseline["misses"]), set(trial["misses"])
        rounds.append(dict(baseline=baseline, trial=trial, outside=outside,
                           gain=sorted(a-b), loss=sorted(b-a)))
        picks.append(selected)
    common = set(picks[0]) & set(picks[1])
    repeated = set.intersection(*(set(p["trial"]["misses"]) for p in rounds))
    return dict(rounds=rounds, common=len(common),
                same=sum(picks[0][i] == picks[1][i] for i in common),
                repeat_miss=sorted(repeated),
                shared_repeat=sorted(repeated.intersection(original["repeat_miss"])))


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
