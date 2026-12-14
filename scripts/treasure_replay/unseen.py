"""Fixed five-candidate, synthetic unseen judgment comparison. Offline only."""
from pathlib import Path
from hashlib import sha256
import json
import replay as r

ROOT = Path(__file__).resolve().parent / "unseen_judge"


def jobs():
    lines = [line.split("|") for line in (ROOT / "cases.txt").read_text().splitlines()]
    r.require(len(lines) == 30 and all(len(v) == (7, 6, 5)[i % 3]
                                      for i, v in enumerate(lines)), "fixture shape")
    docs = [v[0] for v in lines] + [v[5] for v in lines if len(v) > 5]
    past = set()
    for batch in ("old", "new"):
        archive = r.load(batch)
        past.update(d["body"] for d in archive["documents"])
        past.update(q["text"] for q in archive["questions"])
    r.require(len(set(docs)) == 50 and not past.intersection(docs), "duplicate document")
    out = []
    for i, v in enumerate(lines):
        r.require(not r.grams(v[0]).intersection(r.grams(v[2])), f"bigram {i+1}")
        theme = i // 3
        pool = list(range(theme * 3, theme * 3 + 3)) + [30 + theme * 2, 31 + theme * 2]
        for g, query in enumerate(v[1:5] + v[6:]):
            case = i * 5 + g + 1
            shown = sorted(pool, key=lambda n: sha256(f"14/{case}/{n}".encode()).digest())
            targets = [] if g == 3 else [shown.index(i) + 1]
            if g == 4:
                targets.append(shown.index(30 + theme * 2) + 1)
            body = dict(query=query, candidates={str(j): docs[n] for j, n in enumerate(shown, 1)})
            out.append((case, g, targets, body))
    queries = {v[3]["query"] for v in out}
    r.require(len(queries) == 130 and not past.intersection(queries), "duplicate query")
    return sorted(out, key=lambda x: sha256(f"14/order/{x[0]}".encode()).digest())


def correct(group, targets, action, slots):
    if group == 3:
        return action == 0
    if group == 4:
        return action == 2 and set(slots) == set(targets)
    return action == 1 and targets[0] in slots[:1 if group == 0 else 3]


def input_hash():
    bodies = [v[3] for v in jobs()]
    return sha256(json.dumps(bodies, ensure_ascii=False).encode()).hexdigest()
