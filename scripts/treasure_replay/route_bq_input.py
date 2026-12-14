"""Fixed Qwen3.8 Flash comparison for the two native tool prompts."""
from hashlib import sha256
import json
from pathlib import Path
import route_bd_input as baseline

ROOT = Path(__file__).parent / 'route_bq'
PLAN = json.loads((ROOT/'plan.json').read_text())
jobs = baseline.jobs
cases = baseline.cases
Parser = baseline.Parser


def request(arm,q):
    return dict(baseline.request(arm,q), model=PLAN['model'])


def inputs():
    for t,i,k,q in jobs():
        body = json.dumps(request(k,q), ensure_ascii=False).encode()
        yield f'{t} {i} {k} {sha256(body).hexdigest()}'


if __name__ == '__main__':
    print(*inputs(),sep='\n')
