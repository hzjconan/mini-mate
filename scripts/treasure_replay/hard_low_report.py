"""Paired hard-v1 DeepSeek Flash low replay using the Q-B2 scoring and timing rules."""
import json
import hard_report as h
import hard_qb2_report as q

ROOT = h.ROOT.parent / "hard_low"
FROZEN = "02b4506878746893c6e3d03f9aca5853ec469eedcc462cf53c8378ae8c345be2"
DIGEST = "d9d1ce65a82f30ec006f41bea5f7e089e085951f8a3f0697d1e9c63bf09109fc"


def check(plan):
    prior = json.loads((h.ROOT / "plan.json").read_text())
    h.require(plan == dict(prior, thinking=[True], effort=["low"],
                           scope="hard-v1, fixed pools, DeepSeek Flash D-A low"),
              "changed controls")


def report():
    off = h.report()
    qwen = q.report()
    h.verify(ROOT, "frozen.sha256", FROZEN)
    h.verify(ROOT, "archive.sha256", DIGEST)
    plan = json.loads((ROOT / "plan.json").read_text())
    check(plan)
    jobs = h.hard.jobs()
    rounds, picks = [], []
    for turn, original in enumerate(off["rounds"], 1):
        other = qwen["rounds"][turn-1]
        references = dict(baseline=original, trial=other["max"])
        rows = [json.loads(v) for v in (ROOT / f"run{turn}.jsonl").read_text().splitlines()]
        pair, selected = q.evaluate(rows, turn, jobs, plan, references)
        pair["qb2"] = other["on"]
        old, new = set(other["on"]["misses"]), set(pair["on"]["misses"])
        pair.update(gain_qb2=sorted(old-new), loss_qb2=sorted(new-old))
        rounds.append(pair)
        picks.append(selected)
    common = picks[0].keys() & picks[1].keys()
    repeated = set.intersection(*(set(pair["on"]["misses"]) for pair in rounds))
    return dict(rounds=rounds, common=len(common), same=sum(picks[0][i] == picks[1][i] for i in common),
                repeat_miss=sorted(repeated))


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
