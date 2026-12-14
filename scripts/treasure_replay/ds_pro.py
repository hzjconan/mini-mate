"""Matched DeepSeek Pro v3 results and numeric diagnostics, offline only."""
import json
import deepseek_judge as d
import model_judge_dev as m
from ds_response import ERRORS

ROOT = m.ROOT.parent / "judge_ds_pro"
DIGEST = "98bf2c6d3b03cc55fabd6f3eae63a0b52a529a8f62c3618c48e54ae93030421a"


def check_plan(plan):
    expected = dict(m.PLAN, model="deepseek-v4-pro", schema="json_object",
                    input_sha256=m.INPUT_HASH)
    m.r.require(plan == expected, "Pro controls")


def report():
    rows = m.load(ROOT, DIGEST)
    check_plan(json.loads((ROOT / "plan.json").read_text()))
    errors = {b: {} for b in m.PLAN["batches"]}
    for (b, case), row in rows.items():
        if row.get("invalid") is True:
            code = row.pop("error")
            m.r.require(type(code) is int and code in ERRORS, "error code")
            errors[b][case] = ERRORS[code]
        else:
            m.r.require("error" not in row, "unexpected error code")
    flash = m.load(d.ROOT, d.DIGEST)
    a3b = m.load()
    maximum = m.load(d.x.ROOT, d.x.DIGEST)
    results = {}
    for b in m.PLAN["batches"]:
        excluded = {i for (batch, i), row in maximum.items()
                    if batch == b and "timeout_ms" in row}
        results[b] = dict(errors=errors[b], ds_flash=m.compare(b, rows, flash),
                          qwen_flash=m.compare(b, rows), a3b=m.compare(b, rows, a3b),
                          max=m.compare(b, rows, maximum, excluded=excluded))
    return results


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
