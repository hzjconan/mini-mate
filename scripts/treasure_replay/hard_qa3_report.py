"""Offline hard-v1 comparison, with decisions matched across all four baselines."""
import json
import hard_report as h
import hard_qa1_report as qa1
import hard_qa2_report as qa2

ROOT = h.ROOT.parent / "hard_qa3"
FROZEN = "c7ca1e69b476cff980bfcbf78af9f748dda1d2f8964d33f90379debf6e3635a5"
DIGEST = "eb8997704d9d83d321c0c68a74b8873ba108a260df974d92ce4a2d6e142065e5"


def check(plan):
    prior = json.loads((qa2.ROOT / "plan.json").read_text())
    h.require(plan == dict(prior, models=["qwen4-max"],
                           scope="hard-v1, fixed pools, Qwen4 Max v3 off"), "changed controls")
    h.require((ROOT / "schema.json").read_bytes() == (qa2.ROOT / "schema.json").read_bytes(),
              "schema mismatch")


def report():
    prior = qa2.report()
    h.verify(ROOT, "frozen.sha256", FROZEN)
    h.verify(ROOT, "archive.sha256", DIGEST)
    plan = json.loads((ROOT / "plan.json").read_text())
    check(plan)
    reference = dict(rounds=[pair["trial"] for pair in prior["rounds"]],
                     repeat_miss=prior["repeat_miss"])
    result = qa1.compare(reference, ROOT, plan)
    failures = set(prior["all_repeat"])
    for pair in result["rounds"]:
        pair["previous_failures_fixed"] = sorted(failures - set(pair["trial"]["misses"]))
    result["all_repeat"] = sorted(failures.intersection(result["repeat_miss"]))
    choices = {}
    jobs = h.hard.jobs()
    for root in (h.ROOT, qa1.ROOT, qa2.ROOT, ROOT):
        choices[root.name] = []
        for turn in (1, 2):
            rows = [json.loads(line) for line in (root / f"run{turn}.jsonl").read_text().splitlines()]
            choices[root.name].append(h.summarize(rows, turn, jobs, plan["minimum"])[1])
    common = set.intersection(*(set(v) for pair in choices.values() for v in pair))
    result["common_all"] = len(common)
    result["same_all"] = {key: sum(a[i] == b[i] for i in common)
                          for key, (a, b) in choices.items()}
    return result


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
