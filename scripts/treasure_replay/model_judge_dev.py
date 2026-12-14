"""Offline, matched comparison of v3 judgments. No network or credentials."""
from pathlib import Path
from hashlib import sha256
import json
import position_dev as p
import replay as r

ROOT = Path(__file__).resolve().parent / "model_judge"
PLAN = json.loads((ROOT / "plan.json").read_text())
INPUT_HASH = "fa2a3758a48b9c4519405b0eb6e36155aeb46c9d28b1dd97b714f8414e5a0d8c"
DIGEST = '90b1fec5317c492bee42e2d3546933a57d4aa518e8fa1c7a0fb2c8e65732eaa5'


def inputs():
    edits, base = p.load()
    items = [(key, v) for b in PLAN["batches"] for key, v in p.requests(b, edits[b])
             if key[2] == PLAN["arm"]]
    r.require(all(base[b, c, arm]["shown"] == shown for (b,c,arm,shown), _ in items),
              "presentation mismatch")
    encoded = json.dumps([v for _, v in items], ensure_ascii=False).encode()
    r.require(sha256(encoded).hexdigest() == INPUT_HASH, "input mismatch")
    return items


def load(root=ROOT, manifest_hash=DIGEST):
    manifest = r.checked((root / "SHA256SUMS").read_bytes(), manifest_hash)
    for line in manifest.splitlines():
        digest, name = line.split()
        r.checked((root / name).read_bytes(), digest)
    rows = [json.loads(line) for line in (root / "decisions.jsonl").read_text().splitlines()]
    items = inputs()
    r.require(len(rows) == len(items) == PLAN["max_calls"], "incomplete")
    for row, ((b,c,_,shown), _) in zip(rows, items):
        r.require((row["batch"], row["case"], row["shown"]) == (b,c,shown), "order")
    return {(row["batch"],row["case"]): row for row in rows}


def compare(batch, rows, reference=None, *, excluded=frozenset()):
    edits, baseline = p.load()
    report = {"gain": [], "loss": []}
    for label in ["baseline", "trial"]:
        report[label] = dict(scores=[0]*5, tokens=0, latency=[], misses=[],
                             extra_questions=0, context_first=0, context_multiple=0)
    for q, ids, pools, _ in p.prepare(batch, edits[batch]):
        shown = pools[0]
        case = q["case"]
        if case in excluded:
            continue
        target, g = divmod(case-1, 5)
        outcomes = []
        for label in ("baseline", "trial"):
            out = report[label]
            action, picks = 0, []
            if shown:
                if label == "trial":
                    row = rows[batch, case]
                elif reference is not None:
                    row = reference[batch, case]
                else:
                    row = baseline[batch, case, "ranked"]
                r.require(row["shown"] == shown, "pool")
                if row.get("invalid") is True:
                    r.require(set(row) == {"batch", "case", "shown", "metric", "invalid"},
                              "invalid response record")
                    action = None
                    out.setdefault("invalid", []).append(case)
                else:
                    action = row["action"]
                    picks = r.restore(shown, ids, action, row["slots"])
                tokens, latency = r.metric(row["metric"])
                out["tokens"] += tokens
                out["latency"].append(latency)
            ok = action is not None and p.correct(r.GROUPS[g], target+1, action, picks)
            outcomes.append(ok)
            out["scores"][g] += ok
            out["extra_questions"] += action == 2 and g != 4
            out["context_first"] += g == 2 and action == 1 and picks[:1] == [target+1]
            out["context_multiple"] += g == 2 and action == 1 and len(picks)>1
            if not ok:
                out["misses"].append(case)
        if outcomes[0] != outcomes[1]:
            report["gain" if outcomes[1] else "loss"].append(case)
    for label in ("baseline","trial"):
        out = report[label]
        times = out.pop("latency")
        out.update(calls=len(times), ms=r.percentiles(times), total=sum(out["scores"]),
                   passed=None if excluded else all(n>=t for n,t in zip(out["scores"], PLAN["minimum"])))
    return report


if __name__ == "__main__":
    results = load()
    print(json.dumps({b:compare(b, results) for b in PLAN["batches"]}, sort_keys=True))
