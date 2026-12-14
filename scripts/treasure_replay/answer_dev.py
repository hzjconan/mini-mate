"""Prepare synthetic stimuli and compute diagnostics. Never retain reply text."""
from pathlib import Path
from hashlib import sha256
import json
import replay as r

ROOT = Path(__file__).resolve().parent / "quality"
PLAN = json.loads((ROOT / "plan.json").read_text())
SYSTEM = (ROOT / "persona.md").read_text().strip() + "\n\n" + (ROOT / "prompt.txt").read_text().strip()
SIGNALS = ["one", "two", "leak", "question", "denial", "attribution", "internal"]


def cases():
    data = r.load(PLAN["batch"])
    docs = [d["body"] for d in data["documents"]]
    named = {q["case"]: q["text"] for q in data["questions"]}
    items = []

    def add(group, kind, text, ids, x, y, banned=""):
        content = {"用户原话": text, "共同记忆": [docs[int(i)-1] for i in ids.split(",") if i]}
        items.append((group, kind, json.dumps(content, ensure_ascii=False), x, y, banned))

    for j, line in enumerate((ROOT / "cases.txt").read_text().splitlines()):
        i, _, light, serious, x, y = line.split("|")
        if j < 9:
            add("retell", "story", named[(int(i)-1)*5+1], i, x, y)
        add("light", "light", light, i, x, y)
        add("sensitive", "sensitive", serious, i, x, y)
    for j, line in enumerate((ROOT / "special.txt").read_text().splitlines()):
        ids, text, x, y, *extra = line.split("|")
        if j < 3:
            add("retell", "riddle", text, ids, x, y, extra[0])
        else:
            add("uncertain", "ambiguous" if j < 9 else "missing", text, ids, x, y)
    r.require(all(sum(c[0] == g for c in items) == 12 for g in PLAN["groups"]), "groups")
    r.require(len({c[2] for c in items}) == len(items) == 48, "cases")
    return dict(enumerate(items, 1))


def order(turn):
    return sorted(cases(), key=lambda i: sha256(f"14/{turn}/{i}".encode()).digest())


def signals(case, text):
    def hit(words):
        return any(w and w in text for w in words.split("/"))
    return [int(hit(w)) for w in (*case[3:], "？/?", "不记得/没有/没找到/想不起/记不清/没印象/不确定/没听过/没记/不太记得/记不得/忘了/没听你/没有印象/没这/没存/不敢/想不起来/没记录/没听说/没法/没能/没看到/没翻到/没留", "你讲/你说/你教/你给/你跟/你以前/你上次", "候选/检索/数据库/系统提示/记忆列表/用户原话")]
