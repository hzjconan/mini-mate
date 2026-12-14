"""Replay prompt variants against the same model's v3 decisions, without network access."""
import argparse
import json
import model_judge_dev as m
from pc_decision import decide

DIGEST = "9e17c3f42248e420f9fe18e3581fdcb7df591a3a9c586512c49f883f9aa3c315"


PB_DIGEST = "893ff3e882a2f1912163ce45d52bb896dd7512a6195cc6bc99e75530003fee32"


PC_DIGEST = "a589b1fdd9cf67b141cb0e40185f58a1146471bb5cdac5be4ef57dcfae8b36aa"


def load_variant(name, digest):
    root = m.ROOT.parent / ("judge_" + name)
    trial = m.load(root, digest)
    plan = json.loads((root / "plan.json").read_text())
    expected = dict(m.PLAN, version=f"judge-{name}-v1", prompt="prompt.txt")
    if name == "pc":
        expected["schema"] = "decision_pc"
        for row in trial.values():
            action = decide(row["intent"], row["match"], row["slots"], row["shown"])
            m.r.require(action == row["action"], "P-C mapping")
    m.r.require(plan == expected,
                f"{name} plan differs from v3 controls")
    return trial


def results():
    trial = load_variant("pa", DIGEST)
    reference = m.load()
    return {b: m.compare(b, trial, reference) for b in m.PLAN["batches"]}


def pb_results():
    trial = load_variant("pb", PB_DIGEST)
    refs = {"v3": m.load(), "pa": load_variant("pa", DIGEST)}
    return {b: {key: m.compare(b, trial, ref) for key, ref in refs.items()}
            for b in m.PLAN["batches"]}


def pc_results():
    trial = load_variant("pc", PC_DIGEST)
    refs = {"v3": m.load(), "pb": load_variant("pb", PB_DIGEST)}
    return {b: {key: m.compare(b, trial, ref) for key, ref in refs.items()}
            for b in m.PLAN["batches"]}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--variant", choices=["pa", "pb", "pc"], default="pa")
    args = parser.parse_args()
    variants = {"pa": results, "pb": pb_results, "pc": pc_results}
    print(json.dumps(variants[args.variant](), sort_keys=True))
