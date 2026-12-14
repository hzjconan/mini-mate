"""Offline v3 comparisons on identical ranked pools, excluding Max timeouts only in its pair."""
import json
import max_judge as x
import model_judge_dev as m

ROOT = m.ROOT.parent / "judge_ds_flash"
DIGEST = "4f6672c2b417a7c52a7eb4ba532c9fe8fd39668c6ae8dfd8a3ee990b160e7eab"


def check_plan(plan):
    expected = dict(m.PLAN, model="deepseek-flash", schema="json_object",
                    input_sha256=m.INPUT_HASH)
    m.r.require(plan == expected, "DeepSeek controls")


def report():
    rows = m.load(ROOT, DIGEST)
    check_plan(json.loads((ROOT / "plan.json").read_text()))
    a3b = m.load()
    maximum = m.load(x.ROOT, x.DIGEST)
    results = {}
    for b in m.PLAN["batches"]:
        excluded = {i for (batch, i), row in maximum.items()
                    if batch == b and "timeout_ms" in row}
        results[b] = dict(flash=m.compare(b, rows), a3b=m.compare(b, rows, a3b),
                          max=m.compare(b, rows, maximum, excluded=excluded))
    return results


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
