"""Offline scoring of two paired, fixed-pool rounds. Failures stay in denominators."""
import json
import unseen as u
from replay import checked, require, decode, percentiles
from ds_response import ERRORS

FROZEN = "2ebf5438aea0841e37f0d649902a123c39804ae497490cb1e2682f3407049cfc"
DIGEST = "13328e5d789d890fa05bdbf5f2e5a7d79079486ebe40c088bad18edf9c0593df"


def verify(name, digest):
    manifest = checked((u.ROOT / name).read_bytes(), digest)
    for line in manifest.splitlines():
        h, path = line.split()
        checked((u.ROOT / path).read_bytes(), h)


def validate(row, arm, turn, case):
    require((row["arm"], row["turn"], row["case"]) == (arm, turn, case), "order")
    require(type(row["ms"]) is int and row["ms"] > 0, "time")
    fields = {"arm", "turn", "case", "ms"}
    if row.get("error") != 10:
        require(type(row["tokens"]) is int and row["tokens"] > 0, "usage")
        fields.add("tokens")
    if "error" in row:
        require(set(row) == fields | {"error"} and row["error"] in (*ERRORS, 10), "failure")
        return None
    require(set(row) == fields | {"action", "slots"}, "fields")
    action, slots = row["action"], row["slots"]
    decode([1, 2, 3, 4, 5], action, slots)
    return action, sorted(slots) if action == 2 else slots


def score(rows, arm, turn, jobs, minimum):
    require(len(rows) == len(jobs) == 130, "incomplete")
    stats = dict(scores=[0]*5, misses=[], extra_questions=[], errors={}, empty=[0]*5,
                 context_first=0, tokens=0)
    decisions = {}
    for row, (case, group, targets, _) in zip(rows, jobs):
        result = validate(row, arm, turn, case)
        stats["tokens"] += row.get("tokens", 0)
        if result is None:
            stats["errors"][case] = row["error"]
            stats["misses"].append(case)
            continue
        decisions[case] = result
        action, slots = result
        if u.correct(group, targets, action, slots):
            stats["scores"][group] += 1
        else:
            stats["misses"].append(case)
        if group != 4 and action == 2:
            stats["extra_questions"].append(case)
        stats["empty"][group] += action == 0
        stats["context_first"] += group == 2 and action == 1 and slots[:1] == targets
    stats.update(total=sum(stats["scores"]), ms=percentiles([v["ms"] for v in rows]),
                 passed=all(a >= b for a, b in zip(stats["scores"], minimum)))
    return stats, decisions


def report():
    verify("frozen.sha256", FROZEN)
    verify("archive.sha256", DIGEST)
    plan = json.loads((u.ROOT / "plan.json").read_text())
    require(plan["inputs"] == u.input_hash(), "ordered inputs")
    jobs = u.jobs()
    rounds, decisions = [], [[], []]
    for turn in (1, 2):
        arms = []
        for arm in (0, 1):
            data = (u.ROOT / f"run{turn}-{arm}.jsonl").read_text()
            rows = [json.loads(line) for line in data.splitlines()]
            stats, selected = score(rows, arm, turn, jobs, plan["minimum"])
            arms.append(stats)
            decisions[arm].append(selected)
        a, b = [set(v["misses"]) for v in arms]
        rounds.append(dict(arms=arms, only_ds=sorted(b-a), only_qwen=sorted(a-b)))
    common = set.intersection(*(set(v) for pair in decisions for v in pair))
    return dict(models=plan["models"], rounds=rounds, common=len(common),
                same=[sum(a[i] == b[i] for i in common) for a, b in decisions])


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
