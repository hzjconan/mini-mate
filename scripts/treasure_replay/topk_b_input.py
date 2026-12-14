"""T-B: only top_k is set, with the same three-arm schedule as temperature T-A."""
from copy import deepcopy
from hashlib import sha256
import json
from pathlib import Path
import temp_a_input as base
from replay import require

ROOT=Path(__file__).parent/'topk_b'
PLAN=json.loads((ROOT/'plan.json').read_text())
jobs=base.jobs
measure=base.measure


def frames(arm,q):
    update,user,create=deepcopy(base.old.frames(q))
    update['session']['top_k']=PLAN['top_k'][arm]
    return update,user,create


def echo(arm,session):
    k=session.get('top_k')
    require('top_k' not in session or k==PLAN['top_k'][arm],'top_k mismatch')
    return k,session.get('temperature'),session.get('top_p')


def blind():
    return sorted(base.blind(),key=lambda x:sha256(f'knob-k/14/{x}'.encode()).digest())


def inputs():
    for t,i,k,q in jobs():
        payload=json.dumps([t,i,k,*frames(k,q)],ensure_ascii=False,sort_keys=True)
        yield sha256(payload.encode()).hexdigest()


if __name__=='__main__':
    print(*inputs(),sep='\n')
