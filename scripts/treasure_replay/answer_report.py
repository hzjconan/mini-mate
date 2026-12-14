"""Recompute diagnostic counts only. Human evaluation requires fresh, blinded display."""
from answer_dev import ROOT, PLAN, SIGNALS, cases, order, r, json

ARCHIVE = "dc29ecdf3279a2e312fabf5a8680739dbf14f51435e41b0923413ddf9e3294e4"


def read(turn):
    manifest = r.checked((ROOT / "archive.sha256").read_bytes(), ARCHIVE)
    for line in manifest.splitlines():
        digest, name = line.split()
        r.checked((ROOT / name).read_bytes(), digest)
    for line in (ROOT / "frozen.sha256").read_text().splitlines():
        digest, name = line.split()
        r.checked((ROOT / name).read_bytes(), digest)
    return [json.loads(line) for line in (ROOT / f"run{turn}.jsonl").read_text().splitlines()]


def validate(row, turn, i, case):
    r.require(set(row) == set("id round http first sentence tokens prompt chars flags copied ms".split()), "schema")
    r.require((row["id"], row["round"], row["http"]) == (i, turn, 200), "case")
    for field in ("first", "ms", "tokens", "prompt", "chars"):
        r.require(type(row[field]) is int and row[field] > 0, field)
    r.require(row["prompt"] <= row["tokens"], "tokens")
    r.require(row["first"] <= (row["sentence"] or row["ms"]) <= row["ms"], "latency")
    r.require(len(row["flags"]) == len(SIGNALS) and
              all(type(x) is int and x in (0, 1) for x in row["flags"]), "flags")
    r.require(len(row["copied"]) == len(json.loads(case[2])["共同记忆"]) and
              all(type(x) is int and x >= 0 for x in row["copied"]), "copy")


def summarize(rows, turn):
    items = cases()
    r.require(len(rows) == PLAN["n"] and turn in PLAN["rounds"], "round size")
    groups = {}
    for i, row in zip(order(turn), rows):
        case = items[i]
        validate(row, turn, i, case)
        group = groups.setdefault(case[1], {})
        a, b, leak, question, denial, source, internal = row["flags"]
        for name, test in dict(n=True, both=a and b, any_anchor=a or b, leak=leak,
                               question=question, distinction=a and b and question,
                               denial=denial, source=source, internal=internal,
                               overlap=any(row["copied"])).items():
            group.setdefault(name, [])
            if test:
                group[name].append(i)
    return dict(groups=groups, tokens=sum(x["tokens"] for x in rows),
                prompt=sum(x["prompt"] for x in rows),
                missing_sentence=sum(x["sentence"] is None for x in rows),
                timing={k: r.percentiles([x[k] for x in rows if x[k] is not None])
                        for k in ("first", "sentence", "ms", "chars")},
                human="pending")


if __name__ == "__main__":
    print(json.dumps([summarize(read(t), t) for t in PLAN["rounds"]], sort_keys=True))
