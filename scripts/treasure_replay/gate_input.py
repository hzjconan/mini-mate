"""Synthetic inputs for routing during query rewrite. Offline only."""
from hashlib import sha256
import json
from pathlib import Path

ROOT = Path(__file__).parent / 'gate'
PLAN = json.loads((ROOT/'plan.json').read_text())
PROMPT = (ROOT/'prompt.txt').read_text().strip()
PERSONA = (ROOT.parent/'quality/persona.md').read_text().strip()
CASES = (ROOT/'cases.txt').read_text().splitlines()


def jobs():
    for t in (1, 2):
        for i in sorted(range(1, 73), key=lambda n: sha256(f'14/{t}/{n}'.encode()).digest()):
            arms = 'G' if i > 48 else ('AGB' if (i+t)%2 == 0 else 'GBA')
            for arm in arms:
                yield t, i, arm, CASES[i-1]


def request(arm, query):
    gate = arm == 'G'
    data = dict(model=PLAN['model'], thinking={'type':'disabled'}, stream=True,
                stream_options={'include_usage': True}, max_tokens=384,
                messages=[dict(role='system', content=PROMPT if gate else PERSONA),
                          dict(role='user', content=query)])
    if gate:
        data['response_format'] = {'type':'json_object'}
    return data


def inputs():
    for t, i, arm, q in jobs():
        body = json.dumps(request(arm,q), ensure_ascii=False).encode()
        yield f'{t} {i} {arm} {sha256(body).hexdigest()}'


def parse(text):
    def unique(pairs):
        if len(dict(pairs)) != len(pairs):
            raise ValueError('duplicate')
        return dict(pairs)
    try:
        d = json.loads(text, object_pairs_hook=unique)
        route = PLAN['routes'].index(d.pop('route'))
        terms = {'focus':(2,6), 'alias':(2,6), 'phrase':(4,12)} if route in (1,3) else {}
        if d.keys() == terms.keys() and all(isinstance(v,str) and v.strip() for v in d.values()):
            return route, int(all(lo <= len(d[k].strip()) <= hi for k,(lo,hi) in terms.items()))
    except (ValueError, KeyError, TypeError, AttributeError):
        pass
    return -1, 0


if __name__ == '__main__':
    print(*inputs(), sep='\n')
