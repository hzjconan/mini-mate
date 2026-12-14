"""Compare direct replies and real sequential D-A decision plus reply, offline."""
import json
import action_input as a
import answer_report as base
from replay import checked, require, percentiles

FROZEN = "585002228714e66515e6ba928ff27487b6e258c600b6003721e20f456c5391b3"
DIGEST = "7cf19e63d3ab38acd168c9a13e78d05c3cfc2a702026dc83bad342e656fc0f53"


def verify(name, digest):
    manifest = checked((a.DIR / name).read_bytes(), digest)
    for line in manifest.splitlines():
        h, path = line.split()
        checked((a.DIR / path).read_bytes(), h)


def validate(j, delay, body):
    require(set(j) == {"action", "slots", "tokens", "prompt", "ms"}, "judge fields")
    a.system(body, j["action"], j["slots"])
    require(all(type(j[k]) is int for k in ("ms", "tokens", "prompt")), "judge metrics")
    require(type(delay) is int and delay >= j["ms"] >= 0, "judge time")
    if a.pool(body)["candidates"]:
        require(j["ms"] > 0 and j["tokens"] >= j["prompt"] > 0, "judge usage")
    else:
        require(j["tokens"] == j["prompt"] == j["ms"] == j["action"] == 0, "empty pool")


def summarize(rows, turn, cases):
    require(len(rows) == 48, "pairs")
    decisions = {}
    for i, row in zip(a.order(turn), rows):
        require(set(row) == {"first_arm", "delay", "control", "action", "judge"}, "pair fields")
        require(row["first_arm"] == a.first(i, turn), "arm order")
        j = row["judge"]
        validate(j, row["delay"], cases[i][2])
        kind = cases[i][1]
        name = ("empty", "offer", "clarify")[j["action"]]
        decisions.setdefault(kind, {}).setdefault(name, []).append(i)
    result = {arm: base.summarize([row[arm] for row in rows], turn)
              for arm in ("control", "action")}
    judge = [row["judge"] for row in rows if row["judge"]["ms"]]
    result["judge"] = dict(calls=len(judge), ms=percentiles([j["ms"] for j in judge]),
                           tokens=sum(j["tokens"] for j in judge))
    result["decisions"] = decisions
    result["chain"] = dict(tokens=result["judge"]["tokens"] + result["action"]["tokens"],
                           timing={k: percentiles([row["delay"] + row["action"][k]
                                                  for row in rows if row["action"][k] is not None])
                                   for k in ("first", "sentence", "ms")})
    return result


def report():
    verify("frozen.sha256", FROZEN)
    verify("archive.sha256", DIGEST)
    base.read(1)  # Checks the original frozen cases, generation script and source documents.
    cases = a.cases()
    return [summarize([json.loads(v) for v in (a.DIR / f"run{turn}.jsonl").read_text().splitlines()],
                      turn, cases) for turn in (1, 2)]


if __name__ == "__main__":
    print(json.dumps(report(), sort_keys=True))
