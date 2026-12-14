"""Provider adaptation only. Both arms use the frozen R-B tools and messages."""
import json
from hashlib import sha256
from pathlib import Path
import route_bq_input as baseline

ROOT = Path(__file__).parent / 'route_bds'
PLAN = json.loads((ROOT/'plan.json').read_text())
Parser = baseline.Parser
cases = baseline.cases
jobs = baseline.jobs


def request(arm,q):
    data = baseline.request(arm,q)
    del data['enable_thinking']
    return dict(data,model=PLAN['model'],thinking={'type':'disabled'})


def inputs():
    for t,i,k,q in jobs():
        body = json.dumps(request(k,q),ensure_ascii=False).encode()
        yield f'{t} {i} {k} {sha256(body).hexdigest()}'


if __name__=='__main__':
    print(*inputs(),sep='\n')
