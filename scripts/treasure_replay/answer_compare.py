"""Offline comparison of two archived answer runs with shared stimuli and scoring."""
from hashlib import sha256
import json
import answer_report as a
from answer_dev import SYSTEM, PLAN, cases, order, r

ROOT = a.ROOT.parent / "quality_q4"
DIGEST = "687f54d5738331b7802114f5f9c683e5473a6c1949c995610453c3568ac9f563"


def expected_plan():
    items = cases()
    inputs = [[SYSTEM, items[i][2]] for t in PLAN["rounds"] for i in order(t)]
    digest = sha256(json.dumps(inputs, ensure_ascii=False).encode()).hexdigest()
    return dict(PLAN, model="qwen4-35b-a3b", reference="qwen3.8-flash", input_sha256=digest)


def validate_plan(plan):
    r.require(plan == expected_plan(), "answer controls or ordered inputs changed")


def report():
    manifest = r.checked((ROOT / "archive.sha256").read_bytes(), DIGEST)
    for line in manifest.splitlines():
        digest, name = line.split()
        r.checked((ROOT / name).read_bytes(), digest)
    validate_plan(json.loads((ROOT / "plan.json").read_text()))
    results = []
    for turn in PLAN["rounds"]:
        rows = (ROOT / f"run{turn}.jsonl").read_text().splitlines()
        results.append(dict(baseline=a.summarize(a.read(turn), turn),
                            trial=a.summarize([json.loads(row) for row in rows], turn)))
    return results


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
