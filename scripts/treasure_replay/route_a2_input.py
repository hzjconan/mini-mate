"""R-A2 shares the exact R-A1 jobs, instructions and parser."""
import json
from hashlib import sha256
from pathlib import Path
import route_a_input as base

ROOT = Path(__file__).parent / 'route_a2'
PLAN = json.loads((ROOT/'plan.json').read_text())
jobs = base.jobs


def request(arm, q):
    data = base.request(arm, q)
    del data['thinking']
    data.update(model=PLAN['model'], enable_thinking=PLAN['enable_thinking'])
    return data


class Parser(base.Parser):
    def finish(self):
        result = super().finish()
        result['marker'] = 'DRPS'.index(self.raw.lstrip()[1]) if self.prefix is not None else -1
        return result


def inputs():
    for t, i, k, q in jobs():
        body = json.dumps(request(k,q),ensure_ascii=False).encode()
        yield f'{t} {i} {k} {sha256(body).hexdigest()}'


if __name__ == '__main__':
    print(*inputs(),sep='\n')
