"""Paired hard-v1 DeepSeek Pro low comparisons with Pro off and Flash low."""
import json
from collections import Counter
from replay import GROUPS, percentiles
import hard_report as h
import hard_low_report as low
import hard_pro_report as pro

ROOT = h.ROOT.parent / "hard_pro_low"
FROZEN = "abc01e244a4453761ce72d016b0d81b02a4ecd14cdd8868ae1866a8b7694655e"
DIGEST = "a3e431e18bec81d242d003ee717dbd925983288080acde1c3c8b84d068c642c2"


def check(plan):
    original = json.loads((pro.ROOT / "plan.json").read_text())
    flash = json.loads((low.ROOT / "plan.json").read_text())
    scope = "hard-v1, fixed pools, DeepSeek Pro D-A low"
    h.require(plan == dict(original, thinking=[True], effort=["low"], scope=scope)
              == dict(flash, models=["deepseek-v4-pro"], scope=scope), "changed controls")


def summarize(rows, turn, jobs, minimum):
    clean = [low.q.clean(v) if v.get("error", 0) < 10 else v for v in rows]
    stats, selected = pro.summarize(clean, turn, jobs, minimum)
    stats["stream_seen"] = sum(v.get("seen", False) for v in rows)
    return stats, selected


def report():
    original, flash = pro.report(), low.report()
    h.verify(ROOT, "frozen.sha256", FROZEN)
    h.verify(ROOT, "archive.sha256", DIGEST)
    plan = json.loads((ROOT / "plan.json").read_text())
    check(plan)
    jobs = h.hard.jobs()
    rounds, picks = [], []
    for turn, old in enumerate(original["rounds"], 1):
        rows = [json.loads(line) for line in (ROOT / f"run{turn}.jsonl").read_text().splitlines()]
        stats, selected = summarize(rows, turn, jobs, plan["minimum"])
        outside = Counter(("empty", "offer", "clarify")[selected[i][0]] if i in selected
                          else "failure" for i, g, _, _ in jobs if g == 3)
        pair = dict(on=stats, off=old["trial"], outside=outside, by_group={})
        a, b = set(old["trial"]["misses"]), set(stats["misses"])
        pair.update(gain_off=sorted(a-b), loss_off=sorted(b-a))
        for index, name in enumerate(GROUPS):
            group = [v for v, job in zip(rows, jobs) if job[1] == index]
            times = [v["ms"] for v in group if "ms" in v]
            pair["by_group"][name] = dict(n=len(group), ms=percentiles(times), measured=len(times),
                                          reasoning=sum(v.get("reasoning") or 0 for v in group),
                                          over_3s=sum(ms > 3000 for ms in times))
        pair["flash"] = flash["rounds"][turn-1]["on"]
        a, b = set(pair["flash"]["misses"]), set(pair["on"]["misses"])
        pair.update(gain_flash=sorted(a-b), loss_flash=sorted(b-a))
        rounds.append(pair)
        picks.append(selected)
    common = picks[0].keys() & picks[1].keys()
    repeated = set.intersection(*(set(pair["on"]["misses"]) for pair in rounds))
    return dict(rounds=rounds, common=len(common), same=sum(picks[0][i] == picks[1][i] for i in common),
                repeat_miss=sorted(repeated))


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
