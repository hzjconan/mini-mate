"""Compare D-A and D-B with frozen inputs, including per-round changes."""
import json
import da
import model_judge_dev as m

ROOT = m.ROOT.parent / "judge_db"
DIGESTS = ["ed976118f7d69487186f2fed01d83f0d743090342dd56fc5cf94a3b2aabfea39", "f2202c534cf7d46b2ae3bcf6c52869889f06a934d13bb9231667da248b61d009"]


def check_prompt(a, b):
    left, right = a.splitlines(keepends=True), b.splitlines(keepends=True)
    m.r.require(len(left) == len(right) and
                [i for i, pair in enumerate(zip(left, right)) if pair[0] != pair[1]] == [1],
                "only the recall paragraph may differ")


def empty_targets(rows):
    """Count empty actions despite all targets being present, by group."""
    edits, _ = m.p.load()
    counts = [0] * 5
    for b in m.PLAN["batches"]:
        for q, ids, pools, _ in m.p.prepare(b, edits[b]):
            case = q["case"]
            idx, group = divmod(case - 1, 5)
            shown = pools[0]
            if group == 3 or ids[idx] not in shown or (group == 4 and ids[idx + 30] not in shown):
                continue
            counts[group] += rows[b, case].get("action") == 0
    return counts


def report():
    m.r.require((ROOT / "plan.json").read_bytes() == (da.ROOT / "plan.json").read_bytes(),
                "different plans")
    check_prompt((da.ROOT / "prompt.txt").read_text(), (ROOT / "prompt.txt").read_text())
    original = [da.load_round(da.ROOT / str(i), h)[0] for i, h in enumerate(da.DIGESTS, 1)]
    runs = [da.load_round(ROOT / str(i), h) for i, h in enumerate(DIGESTS, 1)]
    trial = [rows for rows, _ in runs]
    shared = [k for k in original[0] if all("action" in r[k] for r in original + trial)]
    paired = [{b: m.compare(b, new, old) for b in m.PLAN["batches"]}
              for old, new in zip(original, trial)]
    return dict(da=da.arm(*original, shared), db=da.arm(*trial, shared), shared=len(shared),
                paired=paired, errors=[e for _, e in runs],
                empty_targets=[empty_targets(rows) for rows in original + trial])


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
