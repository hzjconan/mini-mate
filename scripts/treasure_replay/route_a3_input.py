"""Fixed R-A2 protocol, new model and numeric diagnostics after scoring."""
import json
from hashlib import sha256
from pathlib import Path
import route_a2_input as old

ROOT = Path(__file__).parent / 'route_a3'
PLAN = json.loads((ROOT/'plan.json').read_text())
jobs = old.jobs


def request(arm, q):
    return dict(old.request(arm, q), model=PLAN['model'])


def error_code(result, text):
    if result['route'] >= 0:
        return 0
    marker = result['marker']
    if marker == -1:
        return 1
    if marker in (0,3):
        return 3 if result['blocked'] else 2
    if marker == 2:
        return 4
    payload = text.strip()[3:].strip()
    if not payload:
        return 5
    if any(x in payload for x in '<>＜＞'):
        return 12
    if not payload.startswith('{'):
        return 6
    try:
        pairs, end = json.JSONDecoder(object_pairs_hook=list).raw_decode(payload)
    except ValueError:
        return 7
    if end != len(payload):
        return 8
    if len(dict(pairs)) != len(pairs):
        return 9
    if set(dict(pairs)) != {'focus','alias','phrase'}:
        return 10
    if any(not isinstance(v,str) or not v.strip() for k,v in pairs):
        return 11
    return 13


class Parser(old.Parser):
    def finish(self):
        result = super().finish()
        result['error'] = error_code(result, self.raw)
        return result


def inputs():
    for t,i,k,q in jobs():
        body = json.dumps(request(k,q),ensure_ascii=False).encode()
        yield f'{t} {i} {k} {sha256(body).hexdigest()}'


if __name__ == '__main__':
    print(*inputs(),sep='\n')
