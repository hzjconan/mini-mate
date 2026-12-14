"""Same-prompt DeepSeek Flash retest, with no repair of rejected outputs."""
import json
import deepseek_judge as f
import model_judge_dev as m
from ds_response import ERRORS
from ds_detail import SHAPES

ROOT = m.ROOT.parent / "judge_ds_diagnostic"
DIGEST = "65cdb139385d601498d05f3292d285b38b455fae1b19b834d52b2017c0a1a1e0"


def report():
    previous = m.load(f.ROOT, f.DIGEST)
    rows = m.load(ROOT, DIGEST)
    f.check_plan(json.loads((ROOT / "plan.json").read_text()))
    m.r.require((ROOT / "plan.json").read_bytes() == (f.ROOT / "plan.json").read_bytes(),
                "different plans")
    results = {}
    for b in m.PLAN["batches"]:
        errors = {}
        for (batch, case), row in rows.items():
            if batch != b or not row.get("invalid"):
                continue
            code = row.pop("error")
            action, shape = row.pop("detail")
            m.r.require(type(code) is int and code in ERRORS and type(action) is int
                        and -1 <= action <= 2 and type(shape) is int
                        and 0 <= shape < len(SHAPES), "diagnostic codes")
            errors[case] = [ERRORS[code], ["empty", "offer", "clarify", "unknown"][action],
                            SHAPES[shape]]
        pair = m.compare(b, rows, previous)
        old = set(pair["baseline"].get("invalid", []))
        current = set(errors)
        results[b] = dict(pair=pair, errors=errors, repeat=sorted(old & current),
                          recovered=sorted(old - current), new=sorted(current - old))
    return results


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
