"""Compare two fixed v3 runs with two D-A runs, preserving all invalid decisions."""
import json
import ds_diagnostic as d
import model_judge_dev as m
from da_fields import FIELDS
from ds_response import ERRORS

ROOT = m.ROOT.parent / "judge_da"
DIGESTS = ["c2ab490a15937a70aec6f03f906e1d0dc12c2ae5df4fbefa5ab190baca6ca565", "2baaf815402288bdae733d70bb58d1bd38d7ab36f42967a5bb6ac3b9f9d830a7"]


def load_round(root, digest):
    rows = m.load(root, digest)
    errors = {}
    for (batch, case), row in rows.items():
        if row.get("invalid"):
            code = row.pop("error")
            action, shape = row.pop("detail")
            m.r.require(code in ERRORS and -1 <= action <= 2 and 0 <= shape < len(d.SHAPES),
                        "diagnostic codes")
            reason = FIELDS[row.pop("field_code")] if code == 3 and "field_code" in row else ERRORS[code]
            errors[f"{batch}/{case}"] = [reason, action, d.SHAPES[shape]]
    return rows, errors


def decision(row):
    action, slots = row["action"], row["slots"]
    return action, sorted(slots) if action == 2 else slots


def arm(first, second, shared):
    common = [k for k in first if "action" in first[k] and "action" in second[k]]
    same = sum(decision(first[k]) == decision(second[k]) for k in common)
    return dict(requests=len(first), valid_both=len(common), same_decision=same,
                same_shared=sum(decision(first[k]) == decision(second[k]) for k in shared),
                ms=[m.r.percentiles([v["metric"][1] for v in rows.values()])
                    for rows in (first, second)],
                batches={b: m.compare(b, second, first) for b in m.PLAN["batches"]})


def report():
    first = m.load(d.f.ROOT, d.f.DIGEST)
    second, _ = load_round(d.ROOT, d.DIGEST)
    runs = [load_round(ROOT / str(i), digest) for i, digest in enumerate(DIGESTS, 1)]
    plan = json.loads((ROOT / "plan.json").read_text())
    original = json.loads((d.f.ROOT / "plan.json").read_text())
    d.f.check_plan(original)
    m.r.require(plan == dict(original, prompt="prompt.txt", rounds=2), "D-A controls")
    third, fourth = [rows for rows, _ in runs]
    shared = [k for k in first if all("action" in r[k] for r in (first, second, third, fourth))]
    return dict(v3=arm(first, second, shared), da=arm(third, fourth, shared),
                shared=len(shared), errors=[e for _, e in runs])


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
