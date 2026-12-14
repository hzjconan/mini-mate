"""Offline preparation and replay for paired candidate presentation on revised dev data."""
import json
from pathlib import Path
from hashlib import sha256
import replay as r

ROOT = Path(__file__).resolve().parent / "position"
PLAN = json.loads((ROOT / "plan.json").read_text())
ARMS = PLAN["arms"]
r.require(PLAN["manifest"] == r.MANIFEST, "source archive")


def prepare(batch, edits):
    archive = r.load(batch)
    plan = r.prepare(archive, PLAN["seed"])
    ids = plan["ids"]
    docs = archive["documents"]
    index = [(d["id"], r.normalize(d["name"]), [r.grams(d[f]) for f in r.FIELDS])
             for d in docs]
    r.require(set(edits) == set(archive["edits"]), "rewrite scope")
    for q, original in zip(plan["queries"], archive["questions"]):
        key = str(q["case"])
        rewrite = edits[key] if key in edits else original
        hits = r.scores(index, dict(rewrite, text=q["text"]))
        pools = [r.present(hits, ids, order) for order in (list(range(1, 6)), q["order"])]
        r.require(set(pools[0]) == set(pools[1]), "different pools")
        yield q, ids, pools, hits


def requests(batch, edits):
    docs = r.load(batch)["documents"]
    for i, (q, ids, pools, _) in enumerate(prepare(batch, edits)):
        if not pools[0]:
            continue
        for arm in (i % 2, 1 - i % 2):
            shown = pools[arm]
            body = dict(query=q["text"], candidates={
                str(j): docs[ids.index(n)]["body"] for j, n in enumerate(shown, 1)})
            yield [batch, q["case"], ARMS[arm], shown], body


def correct(group, target, action, picked):
    if group == "outside":
        return action == 0
    if group == "ambiguous":
        return action == 2 and set(picked) == {target, target + 30}
    return action == 1 and target in picked[:1 if group == "named" else 3]


def load():
    manifest = r.checked((ROOT / "SHA256SUMS").read_bytes(), DIGEST)
    for line in manifest.splitlines():
        digest, name = line.split()
        r.checked((ROOT / name).read_bytes(), digest)
    edits = json.loads((ROOT / "edits.json").read_text())
    rows = {}
    for line in (ROOT / "decisions.jsonl").read_text().splitlines():
        row = json.loads(line)
        key = (row["batch"], row["case"], row["arm"])
        r.require(key not in rows and key[0] in PLAN["batches"] and key[2] in ARMS,
                  "invalid or duplicated key")
        rows[key] = row
    return edits, rows


def evaluate(batch, edits, rows):
    for value in edits.values():
        r.validate_text(value, ("focus", "alias", "phrase", "intent"), ("metric",))
        r.metric(value["metric"])
    report = {k: dict(count=0, gain=[], loss=[], changed_action=0, changed_choice=0)
              for k in ("changed", "same", "no_pool")}
    times = {a: [] for a in ARMS}
    for arm in ARMS:
        report[arm] = dict(scores=[0]*5, misses=[], tokens=0, unnecessary=0,
                           context_first=0, context_multiple=0)
    report["raw"] = [0]*5
    seen = set()
    report["id_control"] = {"original": [0]*5, "reverse": [0]*5}
    for q, ids, pools, hits in prepare(batch, edits):
        case = q["case"]
        target, idx = divmod(case - 1, 5)
        target += 1
        group = r.GROUPS[idx]
        raw = [ids.index(n)+1 for n in pools[0]]
        for counts, pool in [
            (report["raw"], raw),
            (report["id_control"]["original"], sorted(hits, key=lambda n: (-hits[n], n))[:5]),
            (report["id_control"]["reverse"], sorted(hits, key=lambda n: (-hits[n], -n))[:5]),
        ]:
            if group == "outside":
                counts[idx] += not pool
            elif group == "ambiguous":
                counts[idx] += set(pool[:2]) == {target, target + 30}
            else:
                counts[idx] += target in pool[:1 if group == "named" else 3]
        pair = []
        for arm, shown in zip(ARMS, pools):
            result = report[arm]
            action, picks = 0, []
            if shown:
                key = (batch, case, arm)
                row = rows.get(key)
                r.require(row and row["shown"] == shown, "missing or mismatched presentation")
                seen.add(key)
                action = row["action"]
                picks = r.restore(shown, ids, action, row["slots"])
                tokens, ms = r.metric(row["metric"])
                result["tokens"] += tokens
                times[arm].append(ms)
            ok = correct(group, target, action, picks)
            result["scores"][idx] += ok
            if not ok:
                result["misses"].append(case)
            result["unnecessary"] += action == 2 and idx != 4
            result["context_first"] += idx == 2 and action == 1 and picks[:1] == [target]
            result["context_multiple"] += idx == 2 and action == 1 and len(picks) > 1
            pair.append((ok, action, set(picks)))
        summary = report["no_pool" if not raw else "same" if pools[0] == pools[1] else "changed"]
        summary["count"] += 1
        if pair[0][0] != pair[1][0]:
            summary["gain" if pair[1][0] else "loss"].append(case)
        summary["changed_action"] += pair[0][1] != pair[1][1]
        summary["changed_choice"] += pair[0][2] != pair[1][2]
    r.require(seen == {k for k in rows if k[0] == batch}, "extra decision")
    for arm in ARMS:
        result = report[arm]
        result["total"] = sum(result["scores"])
        result["pass"] = all(n >= threshold for n, threshold in zip(result["scores"], PLAN["minimum"]))
        result["ms"] = r.percentiles(times[arm])
        result["calls"] = len(times[arm])
    report["rewrite_tokens"] = sum(v["metric"][0] for v in edits.values())
    return report


DIGEST = 'f7c0424150ef8fc1c9ff4969b2fc5b5689539c57694e2c94dfbd2c2bf6669f4e'

if __name__ == "__main__":
    changes, decisions = load()
    print(json.dumps({b: evaluate(b, changes[b], decisions) for b in PLAN["batches"]},
                     sort_keys=True, ensure_ascii=False))
