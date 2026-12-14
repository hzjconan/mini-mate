"""Matched six-arm temperature x top-k experiment, numeric signals only."""
from copy import deepcopy
from hashlib import sha256
import json
from pathlib import Path
import temp_a_input as base

ROOT=Path(__file__).parent/'sampling_cross'
PLAN=json.loads((ROOT/'plan.json').read_text())
ARMS=PLAN['arms']
measure=base.measure


def rank(label):
    return sha256(('14/'+label).encode()).digest()


def jobs():
    # Even and odd IDs are fixed and varied. Each position occurs 3 or 4 times per round.
    queries=sorted(base.old.VARIANTS,key=lambda q:rank('variant/'+q))[:10]
    design='ABFCED'
    for t in (1,2):
        for j in sorted(range(10),key=lambda n:rank(f'block/{t}/{n}')):
            for i in ([2*j,2*j+1] if (j+t)%2 else [2*j+1,2*j]):
                order=['ABCDEF'[(ord(x)-65+i)%6] for x in design]
                for k in (order if t==1 else reversed(order)):
                    yield t,i,k,queries[j] if i%2 else base.old.FIXED


def blind():
    pages=[[] for _ in range(8)]
    # Pair complementary arm strata to balance each page without revealing groups.
    for n,k in enumerate(ARMS):
        pool=[]
        for t,p in [(1,0),(1,1),(2,0),(2,1)]:
            ids=sorted(range(p,20,2),key=lambda i:rank(f'blind/{k}/{t}/{i}'))
            pool.append([(t,i,k) for i in ids])
        for j in range(8):
            for h in range(5):
                index=(5*j+h+n//2)%4
                pages[j].append(pool[3-index if n%2 else index].pop())
    return [x for page in pages for x in sorted(page,key=lambda x:rank(f'show/{x}'))]


def frames(arm,q):
    update,user,create=deepcopy(base.old.frames(q))
    update['session']['temperature'],update['session']['top_k']=ARMS[arm]
    return update,user,create


def inputs():
    for t,i,k,q in jobs():
        data=json.dumps([t,i,k,*frames(k,q)],ensure_ascii=False,sort_keys=True)
        yield sha256(data.encode()).hexdigest()


if __name__=='__main__':
    print(*inputs(),sep='\n')
