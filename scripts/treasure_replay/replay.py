"""Offline replay of two frozen synthetic B+C/v3 batches. Python 3.9+, stdlib."""
import argparse
from hashlib import sha256
import json
from math import ceil
from pathlib import Path
import unicodedata

DATA = Path(__file__).resolve().parent / "data"
MANIFEST = "26343f5269e8f68d8d2041934a2978e34daf17e7e0457e01c7e269231a9b3716"
GROUPS = ("named", "paraphrase", "context", "outside", "ambiguous")
FIELDS = ("body", "entity", "mechanism", "scene", "cue")
TERMS = ("text", "focus", "alias", "phrase")
K = 5


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def checked(content, digest):
    require(sha256(content).hexdigest() == digest, "SHA-256 mismatch")
    return content.decode("utf-8")


def load(batch):
    require(batch in ("old", "new"), "batch")
    manifest = checked((DATA / "SHA256SUMS").read_bytes(), MANIFEST)
    files = {}
    for line in manifest.splitlines():
        digest, name = line.split()
        files[name] = checked((DATA / name).read_bytes(), digest)
    params = json.loads(files["parameters.json"])
    require((params["seed"], params["round"], params["k"]) == (14, 1, K), "parameters")
    result = {"batch": batch, "edits": json.loads(files[batch + "-edits.json"])}
    for kind in ("documents", "questions"):
        result[kind] = [json.loads(s) for s in files[f"{batch}-{kind}.jsonl"].splitlines()]
    return result


def question_ids():
    # Same SplitMix64/Fisher-Yates as the Swift probe. Seed 14 + round 1.
    ids = [i for i in range(1, 151) if i <= 50 or i % 5]
    state, mask = 15, (1 << 64) - 1
    for i in range(len(ids) - 1, 0, -1):
        state = (state + 0x9E3779B97F4A7C15) & mask
        z = ((state ^ (state >> 30)) * 0xBF58476D1CE4E5B9) & mask
        z = ((z ^ (z >> 27)) * 0x94D049BB133111EB) & mask
        j = (z ^ (z >> 31)) % (i + 1)
        ids[i], ids[j] = ids[j], ids[i]
    return ids


def normalize(text):
    # Equivalent on the archived BMP text, not a general Swift grapheme implementation.
    folded = unicodedata.normalize("NFKC", text).casefold()
    return "".join(c for c in folded if not c.isspace() and unicodedata.category(c)[0] != "P")


def grams(text):
    text = normalize(text)
    return {text[i:i+2] for i in range(len(text) - 1)}


def scores(index, query):
    terms = [(normalize(query[t]), grams(query[t])) for t in TERMS]
    hits = {}
    for doc_id, name, fields in index:
        best = 0
        for text, tokens in terms:
            if text and text == name:
                best = 1
                break
            for field in fields:
                overlap = len(tokens & field)
                if overlap:
                    best = max(best, overlap / (len(tokens) + len(field) - overlap))
        if best:
            hits[doc_id] = best
    return hits


def decode(pool, action, slots):
    require(type(action) is int and action in (0, 1, 2), "action")
    require(isinstance(slots, list) and all(type(n) is int and 1 <= n <= len(pool)
                                            for n in slots), "slot")
    require(len(set(slots)) == len(slots) and
            len(slots) in ((0,), (1, 2, 3), (2,))[action], "slot count")
    return [pool[n - 1] for n in slots]


def validate_text(row, keys, extra):
    require(set(row) == set(keys) | set(extra), "schema")
    require(all(isinstance(row[k], str) and row[k].strip() for k in keys), "blank text")


def metric(values):
    require(isinstance(values, list) and len(values) == 2
            and all(type(v) is int and v > 0 for v in values), "tokens/ms")
    return values


def percentiles(times):
    return [sorted(times)[ceil(len(times) * p / 100) - 1] for p in (50, 90)]


def ranking(ranks):
    return dict(first=ranks.count(1), three=sum(0 < n <= 3 for n in ranks),
                covered=sum(n > 0 for n in ranks),
                mrr=round(sum(1 / n for n in ranks if n) / len(ranks), 6))


def replay(data):
    docs, queries = data["documents"], data["questions"]
    require(len(docs) == 50 and len(queries) == 130, "batch sizes")
    index, writes, rewrites, judges, serial = [], [], [], [], []
    for i, doc in enumerate(docs, 1):
        validate_text(doc, FIELDS + ("name",), ("id", "index"))
        require(type(doc["id"]) is int and doc["id"] == i, "document order")
        index.append((i, normalize(doc["name"]), [grams(doc[f]) for f in FIELDS]))
        writes.append(metric(doc["index"]))
    require(len({d["body"] for d in docs}) == 50, "duplicate body")
    result = {g: dict(n=0, raw=0, reverse=0, model=0, candidates=0, misses=[])
              for g in GROUPS + ("clean",)}
    result["overlap"] = []
    result["slots"] = 0
    revised = []
    ranks = {g: {"raw": [], "model": []} for g in GROUPS[:3] + ("clean",)}
    for case, q in zip(question_ids(), queries):
        validate_text(q, TERMS + ("intent",),
                      ("case", "overlap", "pool", "action", "slots", "rewrite", "judge"))
        require(type(q["case"]) is int and q["case"] == case, "question order")
        require(q["intent"] in ("specific", "similar", "chat"), "intent")
        group, target = GROUPS[(case - 1) % 5], (case - 1) // 5 + 1
        pair = {target, target + 30}
        body = docs[target - 1]["body"]
        overlap = group == "paraphrase" and bool(grams(body) & grams(q["text"]))
        require(q["overlap"] is overlap, f"case {case} overlap")
        if overlap:
            result["overlap"].append(case)
        text = data["edits"].get(str(case), q["text"])
        require(isinstance(text, str) and text.strip(), "blank edit")
        if group == "paraphrase":
            require(grams(text) and not grams(body) & grams(text), f"case {case} edit")
        revised.append(text)

        hits = scores(index, q)
        pool = sorted(hits, key=lambda i: (-hits[i], i))[:K]
        reverse = sorted(hits, key=lambda i: (-hits[i], -i))[:K]
        require(pool == q["pool"] and all(type(i) is int for i in q["pool"]),
                f"case {case} candidate mismatch")
        picks = decode(pool, q["action"], q["slots"])
        rewrites.append(metric(q["rewrite"]))
        if pool:
            judges.append(metric(q["judge"]))
        else:
            require(q["judge"] is None, "unexpected judge")
        serial.append(rewrites[-1][1] + (judges[-1][1] if pool else 0))
        result["slots"] += len(pool)

        # Raw ranking has no intent/clarification decision. Report only pair coverage
        # at two and empty-pool rate for these groups, never a raw action total.
        if group == "outside":
            raw, rev, ok = not pool, not reverse, q["action"] == 0
        elif group == "ambiguous":
            raw, rev = set(pool[:2]) == pair, set(reverse[:2]) == pair
            ok = q["action"] == 2 and set(picks) == pair
        else:
            k = 1 if group == "named" else 3
            raw, rev = target in pool[:k], target in reverse[:k]
            ok = q["action"] == 1 and target in picks[:k]
        for key in ([group, "clean"] if group == "paraphrase" and not overlap else [group]):
            row = result[key]
            row["n"] += 1
            row["raw"] += raw
            row["reverse"] += rev
            row["model"] += ok
            row["candidates"] += bool(pool)
            if key in ranks:
                for source, order in (("raw", pool), ("model", picks if q["action"] == 1 else [])):
                    ranks[key][source].append(order.index(target) + 1 if target in order else 0)
            if not ok:
                row["misses"].append(case)

    require(len(set(revised)) == len({q["text"] for q in queries}) == 130, "duplicate question")
    require(set(map(str, result["overlap"])) == set(data["edits"]), "edit scope")
    for group, orders in ranks.items():
        result[group]["ranking"] = {name: ranking(order) for name, order in orders.items()}
    result["model"] = sum(result[g]["model"] for g in GROUPS)
    for name, calls in (("index", writes), ("rewrite", rewrites), ("judge", judges)):
        result[name] = dict(calls=len(calls), tokens=sum(c[0] for c in calls),
                            ms=percentiles([c[1] for c in calls]))
    result["online_tokens"] = result["rewrite"]["tokens"] + result["judge"]["tokens"]
    result["all_tokens"] = result["online_tokens"] + result["index"]["tokens"]
    result["serial_ms"] = percentiles(serial)
    return result


def validate_permutation(values, size):
    require(all(type(n) is int for n in values)
            and sorted(values) == list(range(1, size + 1)), "invalid permutation")


def present(hits, ids, order):
    """Map original IDs to new IDs before tie breaking; shuffle the resulting top K."""
    validate_permutation(ids, 50)
    validate_permutation(order, K)
    require(all(type(i) is int and 1 <= i <= 50 and 0 < score <= 1
                for i, score in hits.items()), "invalid hit")
    pool = sorted(hits, key=lambda i: (-hits[i], ids[i - 1]))[:K]
    return [ids[pool[n - 1] - 1] for n in order if n <= len(pool)]


def restore(shown, ids, action, slots):
    """Map a fresh decision on this exact presentation back to original IDs."""
    validate_permutation(ids, 50)
    require(len(shown) <= K and len(set(shown)) == len(shown)
            and all(type(i) is int and i in ids for i in shown), "invalid presentation")
    return [ids.index(i) + 1 for i in decode(shown, action, slots)]


def prepare(data, seed):
    """Only prepare new IDs and presentation positions. No judgment reuse."""
    replay(data)
    require(type(seed) is int and 0 <= seed < 2**64, "seed")
    batch = data["batch"]

    def permutation(label, size):
        def key(i):
            return sha256(f"{seed}/{batch}/{label}/{i}".encode()).digest()
        return sorted(range(1, size + 1), key=key)

    queries = [dict(case=q["case"], text=data["edits"].get(str(q["case"]), q["text"]),
                    order=permutation(q["case"], K)) for q in data["questions"]]
    return dict(seed=seed, ids=permutation("documents", 50), queries=queries)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--prepare", type=int, metavar="SEED")
    args = parser.parse_args()
    run = replay if args.prepare is None else lambda data: prepare(data, args.prepare)
    print(json.dumps({name: run(load(name)) for name in ("old", "new")},
                     sort_keys=True, ensure_ascii=False, indent=2))
