"""Offline matched v3 judgments. Both references use the same ranked pools."""
import json
import model_judge_dev as m

ROOT = m.ROOT.parent / "judge_max"
DIGEST = "1ff0e04c7c150b5aaaba9021ee064c8aeb0aa77db6b9bb0ad0664c98feffc11d"


def check_plan(plan):
    m.r.require(plan == dict(m.PLAN, model="qwen4-max"), "changed controls")


def missing_targets(batch, edits):
    missing = []
    for q, ids, pools, _ in m.p.prepare(batch, edits):
        index, group = divmod(q["case"] - 1, 5)
        if m.r.GROUPS[group] == "outside":
            continue
        targets = {ids[index]}
        if m.r.GROUPS[group] == "ambiguous":
            targets.add(ids[index + 30])
        if not targets.issubset(pools[0]):
            missing.append(q["case"])
    return sorted(missing)


def report():
    trial = m.load(ROOT, DIGEST)
    check_plan(json.loads((ROOT / "plan.json").read_text()))
    reference = m.load()
    edits, _ = m.p.load()
    result = {}
    for b in m.PLAN["batches"]:
        timeouts = {}
        for (batch, case), row in trial.items():
            if batch == b and "timeout_ms" in row:
                m.r.require(set(row) == {"batch", "case", "shown", "timeout_ms"} and
                            type(row["timeout_ms"]) is int and row["timeout_ms"] > 0, "timeout")
                timeouts[case] = row["timeout_ms"]
        result[b] = dict(flash=m.compare(b, trial, excluded=timeouts),
                         a3b=m.compare(b, trial, reference, excluded=timeouts),
                         timeouts_ms=timeouts, missing_targets=missing_targets(b, edits[b]))
    return result


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
