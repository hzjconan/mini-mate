"""T-A paired offline replay of the fixed DeepSeek Flash D-A judgment task."""
from pathlib import Path
import json
import unseen_report as base
from replay import require, percentiles, checked
from thinking_metrics import metrics

ROOT = Path(__file__).resolve().parent / "thinking_a"
FROZEN = "95ee4cc98c01990091a5755e926a881026466e48fe5a52949310623711f0b7e7"
DIGEST = "46fe5a133e463a3605b1df5510045d3b7bf6ec50d525405fee5fb91dc1ecfe42"


def verify(name, expected):
    manifest = checked((ROOT / name).read_bytes(), expected)
    for line in manifest.splitlines():
        digest, path = line.split()
        checked((ROOT / path).read_bytes(), digest)


def reduce_row(row):
    data = row.copy()
    if data.get("error") == 10:
        return data
    first = data.pop("first")
    require((first is None and "error" in data) or
            (type(first) is int and 0 < first <= data["ms"]), "first content")
    usage = dict(total_tokens=data["tokens"], prompt_tokens=data.pop("prompt"),
                 completion_tokens=data.pop("completion"),
                 completion_tokens_details=dict(reasoning_tokens=data.pop("reasoning")))
    metrics(usage, bool(data["arm"]))
    return data


def summarize(rows, arm, turn, jobs, minimum):
    stats, selected = base.score([reduce_row(v) for v in rows], arm, turn, jobs, minimum)
    measured = [v for v in rows if "tokens" in v]
    reasoning = [v["reasoning"] for v in measured if v["reasoning"] is not None]
    first = [v["first"] for v in measured if v["first"] is not None]
    stats.update(first=percentiles(first) if first else None, first_n=len(first),
                 prompt=sum(v["prompt"] for v in measured),
                 completion=sum(v["completion"] for v in measured),
                 reasoning=sum(reasoning), reasoning_n=len(reasoning),
                 positive=sum(n > 0 for n in reasoning),
                 reasoning_dist=percentiles(reasoning) if reasoning else None)
    return stats, selected


def report():
    verify("frozen.sha256", FROZEN)
    verify("archive.sha256", DIGEST)
    base.verify("frozen.sha256", base.FROZEN)
    plan = json.loads((ROOT / "plan.json").read_text())
    require(plan["inputs"] == base.u.input_hash(), "ordered inputs")
    jobs = base.u.jobs()
    rounds, decisions = [], [[], []]
    for turn in (1, 2):
        arms = []
        for arm in (0, 1):
            lines = (ROOT / f"run{turn}-{arm}.jsonl").read_text().splitlines()
            stats, selected = summarize([json.loads(line) for line in lines], arm, turn,
                                        jobs, plan["minimum"])
            arms.append(stats)
            decisions[arm].append(selected)
        off, low = [set(v["misses"]) for v in arms]
        rounds.append(dict(arms=arms, gains=sorted(off-low), losses=sorted(low-off)))
    common = set.intersection(*(set(v) for pair in decisions for v in pair))
    return dict(rounds=rounds, common=len(common),
                same=[sum(a[i] == b[i] for i in common) for a, b in decisions])


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
