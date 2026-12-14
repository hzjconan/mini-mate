"""Offline Q-A2 comparison against both prior hard-v1 baselines."""
import json
import hard_qa1_report as previous
import hard_report as h

ROOT = h.ROOT.parent / "hard_qa2"
FROZEN = "9dbc5b67399d184194218d5f04424b719b4fd0790083aeb4747de70b3a52bb20"
DIGEST = "44aec38c3099976782f284ecfd21d2dcd794e928d829be62cbce22bd2cb7d196"


def check(plan):
    prior = json.loads((previous.ROOT / "plan.json").read_text())
    h.require(plan == dict(prior, models=["qwen4-35b-a3b"],
                           scope="hard-v1, fixed pools, Qwen4 35B v3 off"), "changed controls")
    h.require((ROOT / "schema.json").read_bytes() == (previous.ROOT / "schema.json").read_bytes(),
              "schema mismatch")


def report():
    prior = previous.report()
    h.verify(ROOT, "frozen.sha256", FROZEN)
    h.verify(ROOT, "archive.sha256", DIGEST)
    plan = json.loads((ROOT / "plan.json").read_text())
    check(plan)
    reference = dict(rounds=[pair["trial"] for pair in prior["rounds"]],
                     repeat_miss=prior["repeat_miss"])
    result = previous.compare(reference, ROOT, plan)
    for pair, old in zip(result["rounds"], prior["rounds"]):
        ds = set(old["baseline"]["misses"])
        current = set(pair["trial"]["misses"])
        pair.update(gain_ds=sorted(ds-current), loss_ds=sorted(current-ds))
    result["all_repeat"] = sorted(set(result["shared_repeat"]) & set(prior["shared_repeat"]))
    return result


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
