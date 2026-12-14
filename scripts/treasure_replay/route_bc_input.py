"""Boundary pairs. Only user utterances, never labels, are submitted."""
import json
from hashlib import sha256
from pathlib import Path
import route_ba_input as prior
import route_b_input as rb

ROOT = Path(__file__).parent / 'route_bc'
PLAN = json.loads((ROOT/'plan.json').read_text())
Parser = prior.Parser
request = prior.request


def cases():
    out = {}
    for j,line in enumerate((ROOT/'pairs.txt').read_text().splitlines()):
        family,kind,no,yes = line.split('|')
        out[101+2*j] = (no,0,-1,family)
        code = -1 if kind=='recall' else rb.PLAN['types'].index(kind)
        out[102+2*j] = (yes,1 if code==-1 else 2,code,family)
    for t,i,k,q in prior.jobs():
        if t==1 and k=='A' and i>=73:
            out[i]=(q,0,-1,'legacy')
    return out


def jobs():
    cs = cases()
    first = {}
    for t in (1,2):
        for n,i in enumerate(sorted(cs,key=lambda i:sha256(f'14/{t}/{i}'.encode()).digest())):
            if t==1:
                first[i] = n%2
            for k in ('AB' if (first[i]+t)%2 else 'BA'):
                yield t,i,k,cs[i][0]


def inputs():
    for t,i,k,q in jobs():
        body = json.dumps(request(k,q),ensure_ascii=False).encode()
        yield f'{t} {i} {k} {sha256(body).hexdigest()}'


if __name__=='__main__':
    print(*inputs(),sep='\n')
