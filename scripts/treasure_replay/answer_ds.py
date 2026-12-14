"""Offline comparison of DeepSeek Flash and the archived Qwen answer runs."""
import json
import answer_max as x
import answer_compare as c

ROOT = c.ROOT.parent / "quality_ds"
DIGEST = "574a21a4644eb1d0e4aa9b1177f48482be765a44416a85092ca6581917b1aa6b"


def validate_plan(plan):
    c.r.require(plan == dict(c.expected_plan(), model="deepseek-flash"), "Flash controls")


def report():
    manifest = c.r.checked((ROOT / "archive.sha256").read_bytes(), DIGEST)
    for line in manifest.splitlines():
        digest, name = line.split()
        c.r.checked((ROOT / name).read_bytes(), digest)
    validate_plan(json.loads((ROOT / "plan.json").read_text()))
    results = x.report()
    for turn, result in zip(c.PLAN["rounds"], results):
        rows = (ROOT / f"run{turn}.jsonl").read_text().splitlines()
        result["deepseek"] = c.a.summarize([json.loads(row) for row in rows], turn)
    return results


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
