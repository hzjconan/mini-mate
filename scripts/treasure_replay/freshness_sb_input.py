"""S-B changes only the avoidance rule on a fresh session."""
import json
from hashlib import sha256
from pathlib import Path
import rt4_input as old
import rt5_input as prior

ROOT=Path(__file__).parent/'freshness_sb'
PLAN=json.loads((ROOT/'plan.json').read_text())


def jobs():
    for t,i,q in old.jobs():
        for k in ('AB' if (i+t)%2 else 'BA'):
            yield t,i,k,q


def frames(arm,q):
    return old.frames(q) if arm=='A' else prior.frames('A',q,[])


def measure(history,text,completed):
    result=old.measure(history,text,completed)
    flags=prior.measure(text,completed,[],[])
    for k in ('refusal','mention','command'):
        result[k]=flags[k]
    return result


def inputs():
    for t,i,k,q in jobs():
        payload=json.dumps([t,i,k,*frames(k,q)],ensure_ascii=False,sort_keys=True)
        yield sha256(payload.encode()).hexdigest()


if __name__=='__main__':
    print(*inputs(),sep='\n')
