"""Replay fixed-memory answer diagnostics for three models. No reply text."""
import json
import answer_compare as c

ROOT = c.ROOT.parent / "quality_max"
DIGEST = "a2e33538f44c0a72094fb166cf49132e3a3a74349ff4376df159c0c20ee0a590"


def validate_plan(plan):
    c.r.require(plan == dict(c.expected_plan(), model="qwen4-max"), "Max controls")


def report():
    manifest = c.r.checked((ROOT / "archive.sha256").read_bytes(), DIGEST)
    for line in manifest.splitlines():
        digest, name = line.split()
        c.r.checked((ROOT / name).read_bytes(), digest)
    validate_plan(json.loads((ROOT / "plan.json").read_text()))
    previous = c.report()
    results = []
    for turn, pair in zip(c.PLAN["rounds"], previous):
        rows = (ROOT / f"run{turn}.jsonl").read_text().splitlines()
        trial = c.a.summarize([json.loads(row) for row in rows], turn)
        results.append(dict(flash=pair["baseline"], a3b=pair["trial"], max=trial))
    return results


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
