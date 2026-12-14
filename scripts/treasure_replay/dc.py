"""D-C replay. Validate the intent-to-action mapping before comparing with D-A."""
import json
import da
import db
import model_judge_dev as m
from dc_response import ERRORS, decide

ROOT = m.ROOT.parent / "judge_dc"
DIGESTS = ["14f2f7b4f8752370f8d9438a1fee91916515c2adb842b07b55636f837fe1c4fd", "ea45f25a543138c1c4e96388ba2ccc50ddc8042ac11d4fd26c05dd351c4237ed"]


def verify(row):
    expected = decide(row["intent"], row["slots"], row["shown"])
    m.r.require(expected == row["action"], "D-C mapping")


def load_round(i, digest):
    rows = m.load(ROOT / str(i), digest)
    errors = {}
    for (batch, case), row in rows.items():
        if row.get("invalid"):
            code = row.pop("error")
            m.r.require(type(code) is int and code in ERRORS, "D-C diagnostic")
            errors[f"{batch}/{case}"] = ERRORS[code]
        else:
            verify(row)
    return rows, errors


def report():
    m.r.require((ROOT / "plan.json").read_bytes() == (da.ROOT / "plan.json").read_bytes(),
                "different plans")
    original = [da.load_round(da.ROOT / str(i), h)[0] for i, h in enumerate(da.DIGESTS, 1)]
    runs = [load_round(i, h) for i, h in enumerate(DIGESTS, 1)]
    trial = [rows for rows, _ in runs]
    shared = [k for k in original[0] if all("action" in r[k] for r in original + trial)]
    paired = [{b: m.compare(b, new, old) for b in m.PLAN["batches"]}
              for old, new in zip(original, trial)]
    return dict(da=da.arm(*original, shared), dc=da.arm(*trial, shared), shared=len(shared),
                paired=paired, errors=[e for _, e in runs],
                empty_targets=[db.empty_targets(rows) for rows in original + trial])


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
