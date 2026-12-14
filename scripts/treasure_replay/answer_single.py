"""Frozen single-call answer inputs and in-memory diagnostics."""
import json
import re
from pathlib import Path
import answer_dev as dev
import hard
from answer_metrics import measure

DIR = Path(__file__).parent / 'quality_single'
SYSTEM = [dev.SYSTEM, dev.SYSTEM + '\n\n' + (DIR / 'rules.txt').read_text().strip()]
WORDS = [tuple(line.split('|')) for line in (DIR / 'pairs.txt').read_text().splitlines()]
OPTIONS = dict(model='deepseek-flash', thinking={'type': 'disabled'}, stream=True,
               stream_options={'include_usage': True}, max_tokens=384)


def cases():
    result = {'D'+str(i): c for i, c in dev.cases().items()}
    for i, g, _, b in hard.jobs():
        if g < 2:
            continue
        data = {'用户原话': b['query'], '共同记忆': list(b['candidates'].values())}
        words = WORDS[2*((i-1)//15)] if g == 4 else ('', '')
        result['H'+str(i)] = ('hard', ('daily', 'outside', 'ambiguous')[g-2],
                              json.dumps(data, ensure_ascii=False), *words, '')
    return result


def jobs():
    items = cases()
    for t in (1, 2):
        order = ['D'+str(i) for i in dev.order(t)] + [i for i in items if i.startswith('H')]
        if t == 1:
            first = {i: k % 2 for k, i in enumerate(order)}
        for i in order:
            for j in range(2):
                yield t, i, (first[i]+t-1+j) % 2, items[i]


def pairs(i):
    n = int(i[1:])
    if i.startswith('D'):
        return [dev.cases()[n][3:5]] if 37 <= n <= 42 else []
    start = 2*((n-1)//15)
    return WORDS[start:start+(1 if n % 15 == 5 else 2)]


def score(i, c, text):
    def hit(words):
        return any(w in text for w in words.split('/'))
    r = measure(c, text)
    r['dual'] = int(r['flags'][3] and any(hit(x) and hit(y) for x, y in pairs(i)))
    r['tag'] = int(bool(re.search(r'(?i)offer|clarify|empty|(?:候选|编号|记忆条目)\s*[:：#]?\s*\d+', text)))
    return r


def inputs():
    from hashlib import sha256
    for t, i, a, c in jobs():
        data = json.dumps([OPTIONS, SYSTEM[a], c[2]], ensure_ascii=False, sort_keys=True)
        yield f'{t} {i} {a} {sha256(data.encode()).hexdigest()}'


if __name__ == '__main__':
    print(*inputs(), sep='\n')
