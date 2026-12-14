"""Fixed hard-v1 judgment baseline. No keys or network needed."""
import json
import hard
import thinking_a_report as t
from replay import checked, require

ROOT = hard.ROOT.parent / "hard_a"
FIXTURE = "b0c9a89a1c4a2896bd94869031bee951ef37d82bd7797a9b2f4a643523c3560a"
PLAN = "2466f9c18f454b0b0471c1fab18a46700408db17b183cdb77109d06c0c255c85"
DIGEST = "1434f4e03477daa0a22e2ed274162d49b20eac75e1c4e30cce5868a00bb4522f"


def verify(root, name, digest):
    for line in checked((root / name).read_bytes(), digest).splitlines():
        h, path = line.split()
        checked((root / path).read_bytes(), h)


def summarize(rows, turn, jobs, minimum):
    stats, decisions = t.summarize(rows, 0, turn, jobs, minimum)
    misses = set(stats["misses"])
    stats["named_slices"] = [sum(g == 0 and (case-1)//5 % 3 == n and case not in misses
                                 for case, g, _, _ in jobs) for n in range(3)]
    return stats, decisions


def report():
    t.base.verify("frozen.sha256", t.base.FROZEN)
    verify(hard.ROOT, "frozen.sha256", FIXTURE)
    verify(ROOT, "frozen.sha256", PLAN)
    verify(ROOT, "archive.sha256", DIGEST)
    plan = json.loads((ROOT / "plan.json").read_text())
    require(plan["inputs"] == hard.input_hash(), "input hash")
    jobs = hard.jobs()
    stats, picks = [], []
    for turn in (1, 2):
        lines = (ROOT / f"run{turn}.jsonl").read_text().splitlines()
        run, choices = summarize([json.loads(line) for line in lines], turn, jobs, plan["minimum"])
        stats.append(run)
        picks.append(choices)
    common = set(picks[0]) & set(picks[1])
    return dict(rounds=stats, common=len(common),
                same=sum(picks[0][i] == picks[1][i] for i in common),
                repeat_miss=sorted(set(stats[0]["misses"]) & set(stats[1]["misses"])))


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
