"""First-response replication. History is local to the scoring process only."""
import json
from hashlib import sha256
from pathlib import Path
from os.path import commonprefix
import freshness_rt_input as sa
from freshness import clean,compare

ROOT=Path(__file__).parent/'rt4'
PLAN=json.loads((ROOT/'plan.json').read_text())
FIXED=sa.PLAN['user'][0]
VARIANTS=(ROOT/'queries.txt').read_text().splitlines()


def jobs():
    for t in (1,2):
        order=sorted(range(len(VARIANTS)),key=lambda n:sha256(f'14/{t}/{n}'.encode()).digest())
        for j in order:
            for v in ((0,1) if (j+t)%2 else (1,0)):
                yield t,2*j+v,VARIANTS[j] if v else FIXED


def frames(q):
    return (sa.SESSION,dict(type='conversation.item.create',
            item=dict(type='message',role='user',content=[dict(type='input_text',text=q)])),
            dict(type='response.create'))


def measure(history,text,completed):
    body=clean(text)
    usable=bool(body and completed)
    pairs=[]
    group=0
    if usable:
        pairs=[score+[len(commonprefix([body,old]))]
               for old,score in zip(history,compare(body,history))]
        group=history.index(body)+1 if body in history else len(history)+1
        history.append(body)
    return dict(group=group,chars=len(body),pairs=pairs,usable=int(usable),completed=int(completed))


def inputs():
    for t,i,q in jobs():
        body=json.dumps([t,i,*frames(q)],ensure_ascii=False,sort_keys=True)
        yield sha256(body.encode()).hexdigest()


if __name__=='__main__':
    print(*inputs(),sep='\n')
