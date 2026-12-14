"""DeepSeek Pro hard-v1 offline replay, paired with Flash and Qwen4 Max."""
import json
from collections import Counter
from replay import percentiles
import hard_report as h
import hard_qa1_report as qa1
import hard_qa3_report as qa3

ROOT = h.ROOT.parent / "hard_pro"
FROZEN = "8000f94a7ce2eb84dd5fefac307db082c7cfa6cbab0c40aff3dd6a47ae0dd604"
DIGEST = "6a9610edc432731c7d8af73317cfd106da8fb70c0f882c519129b19ea663617a"


def check(plan):
    prior = json.loads((h.ROOT / "plan.json").read_text())
    h.require(plan == dict(prior, models=["deepseek-v4-pro"],
                           scope="hard-v1, fixed pools, DeepSeek Pro D-A off"), "changed controls")


def summarize(rows, turn, jobs, minimum):
    """Retain HTTP failures in scores without inventing missing measurements."""
    h.require(len(rows) == len(jobs) == 130, "incomplete")
    stats = dict(scores=[0]*5, misses=[], extra_questions=[], errors={}, empty=[0]*5,
                 context_first=0, named_slices=[0]*3)
    selected = {}
    for row, (case, group, targets, _) in zip(rows, jobs):
        if row.get("error") in (11, 12, 13, 14, 15):
            # Transport failures have no usable response or reported token counts.
            code = row["error"]
            expected = dict(case=case, arm=0, turn=turn, error=code)
            if code == 11:
                expected["http"] = row["http"]
                h.require(300 <= row["http"] <= 599, "HTTP status")
            if code != 15:
                h.require(type(row["ms"]) is int and row["ms"] > 0, "elapsed")
                expected["ms"] = row["ms"]
            h.require(row == expected, "stream failure record")
            stats["errors"][case] = code
            stats["misses"].append(case)
            continue
        if "http" in row:
            expected = dict(case=case, arm=0, turn=turn, http=522)
            h.require(row == expected or (row == dict(expected, ms=row.get("ms"))
                      and type(row["ms"]) is int and row["ms"] > 0), "HTTP failure")
            stats["errors"][case] = 522
            stats["misses"].append(case)
            continue
        choice = h.t.base.validate(h.t.reduce_row(row), 0, turn, case)
        if choice is None:
            stats["errors"][case] = row["error"]
            stats["misses"].append(case)
            continue
        selected[case] = choice
        action, slots = choice
        if h.t.base.u.correct(group, targets, action, slots):
            stats["scores"][group] += 1
            if group == 0:
                stats["named_slices"][(case-1)//5 % 3] += 1
        else:
            stats["misses"].append(case)
        if group != 4 and action == 2:
            stats["extra_questions"].append(case)
        stats["empty"][group] += action == 0
        stats["context_first"] += group == 2 and action == 1 and slots[:1] == targets
    for key in ("ms", "first", "reasoning"):
        values = [v[key] for v in rows if v.get(key) is not None]
        stats[key + "_n"] = len(values)
        stats["reasoning_dist" if key == "reasoning" else key] = percentiles(values)
    for key in ("tokens", "prompt", "completion", "reasoning"):
        stats[key] = sum(v.get(key) or 0 for v in rows)
    stats.update(positive=sum(bool(v.get("reasoning")) for v in rows),
                 total=sum(stats["scores"]),
                 passed=all(a >= b for a, b in zip(stats["scores"], minimum)))
    return stats, selected


def report():
    maximum = qa3.report()
    h.verify(ROOT, "frozen.sha256", FROZEN)
    h.verify(ROOT, "archive.sha256", DIGEST)
    plan = json.loads((ROOT / "plan.json").read_text())
    check(plan)
    flash = h.report()
    jobs = h.hard.jobs()
    choices = {}
    rounds = []
    for root in (h.ROOT, qa1.ROOT, qa3.qa2.ROOT, qa3.ROOT, ROOT):
        choices[root.name] = []
        for turn in (1, 2):
            rows = [json.loads(line) for line in (root / f"run{turn}.jsonl").read_text().splitlines()]
            stats, picks = summarize(rows, turn, jobs, plan["minimum"])
            choices[root.name].append(picks)
            if root != ROOT:
                continue
            reference = flash["rounds"][turn-1]
            old = set(reference["misses"])
            max_misses = set(maximum["rounds"][turn-1]["trial"]["misses"])
            current = set(stats["misses"])
            outside = Counter(("empty", "offer", "clarify")[picks[i][0]] if i in picks
                              else "failure" for i, g, _, _ in jobs if g == 3)
            rounds.append(dict(baseline=reference, trial=stats, outside=outside,
                               gain=sorted(old-current), loss=sorted(current-old),
                               gain_max=sorted(max_misses-current), loss_max=sorted(current-max_misses)))
    a, b = choices[ROOT.name]
    both = a.keys() & b.keys()
    repeated = set.intersection(*(set(pair["trial"]["misses"]) for pair in rounds))
    result = dict(rounds=rounds, repeat_miss=sorted(repeated), common=len(both),
                  same=sum(a[i] == b[i] for i in both),
                  all_repeat=sorted(repeated & set(maximum["all_repeat"])))
    common = set.intersection(*(set(v) for pair in choices.values() for v in pair))
    result["common_all"] = len(common)
    result["same_all"] = {key: sum(a[i] == b[i] for i in common)
                          for key, (a, b) in choices.items()}
    result["prior_failures"] = {i: [v.get(i) for v in choices[ROOT.name]]
                                for i in maximum["all_repeat"]}
    return result


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
