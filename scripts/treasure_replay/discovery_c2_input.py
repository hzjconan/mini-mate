"""C2 dev comparison. Reuse the previous C byte for byte, change only the discovery block."""
from hashlib import sha256
import json
from pathlib import Path

import discovery_bc_input as old
from discovery_bc_input import decode, m, score

ROOT = Path(__file__).resolve().parent / 'discovery_c2'
RULE = (ROOT / 'rule.txt').read_text().strip()


def jobs():
    for r, n, arm in old.jobs():
        yield r, n, 'C2' if arm == 'B' else 'C'


def request(n, arm):
    if arm not in ('C', 'C2'):
        raise ValueError('arm')
    req = old.request(n, 'C')
    if arm == 'C2':
        req['messages'][0]['content'] = m.request(n-1, 0)['messages'][0]['content'] + '\n' + RULE
    return req


def payload(n, arm):
    return json.dumps(request(n, arm), ensure_ascii=False, sort_keys=True).encode()


def inputs():
    return [f'{r} {n} {a} {sha256(payload(n,a)).hexdigest()}' for r,n,a in jobs()]
