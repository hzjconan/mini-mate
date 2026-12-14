"""Compare two frozen semantic prompts at the same Flash low setting."""
from collections import Counter
import json
import hard_report as h
import hard_low_report as low
import hard_pro_low_report as replay

ROOT = h.ROOT.parent / "hard_short"
FROZEN = "c82de1870240cfb2edab761447148a8fe92e9d84e39815ed3a636a9e0f1a1a82"
DIGEST = "370b4ab834e306436697c91e7fb115c8e26759bfddd354de7dea2224e136b8de"


def check(plan):
    prior = json.loads((low.ROOT / "plan.json").read_text())
    h.require(plan == dict(prior, prompts=["hard_short/prompt.txt"],
                           scope="hard-v1, fixed pools, DeepSeek Flash short low"), "controls")
    full, short = [(ROOT.parent / name).read_bytes().splitlines(keepends=True)
                   for name in (prior["prompts"][0], plan["prompts"][0])]
    h.require(full[:1] == short[:1] and full[3:] == short[3:] and full[1:3] != short[1:3],
              "prompt boundaries")


def report():
    baseline = low.report()
    h.verify(ROOT, "frozen.sha256", FROZEN)
    h.verify(ROOT, "archive.sha256", DIGEST)
    plan = json.loads((ROOT / "plan.json").read_text())
    check(plan)
    jobs = h.hard.jobs()
    rounds, picks = [], []
    for turn, prior in enumerate(baseline["rounds"], 1):
        rows = [json.loads(line) for line in (ROOT / f"run{turn}.jsonl").read_text().splitlines()]
        stats, selected = replay.summarize(rows, turn, jobs, plan["minimum"])
        old, new = set(prior["on"]["misses"]), set(stats["misses"])
        outside = Counter(("empty", "offer", "clarify")[selected[i][0]] if i in selected
                          else "failure" for i, g, _, _ in jobs if g == 3)
        rounds.append(dict(full=prior["on"], short=stats, gain=sorted(old-new),
                           loss=sorted(new-old), outside=outside,
                           over_3s=sum(v.get("ms", 0) > 3000 for v in rows)))
        picks.append(selected)
    common = picks[0].keys() & picks[1].keys()
    repeated = set.intersection(*(set(pair["short"]["misses"]) for pair in rounds))
    return dict(rounds=rounds, common=len(common), same=sum(picks[0][i] == picks[1][i] for i in common),
                repeat_miss=sorted(repeated))


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
