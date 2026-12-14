"""RT-1 reuses RT-0 instructions, with no tool names in user inputs."""
from hashlib import sha256
import json
from pathlib import Path
import route_bc_input as boundary
import rt0_input as rt0

ROOT=Path(__file__).parent/'rt1'
PLAN=json.loads((ROOT/'plan.json').read_text())


def cases():
    old=boundary.cases()
    gate=(ROOT.parent/'gate/cases.txt').read_text().splitlines()
    for group,ids in PLAN['groups'].items():
        for i in ids:
            q=gate[i-1] if i<=72 else old[i][0]
            expected={'recall':1,'play':2}.get(group,0)
            kind=rt0.rb.PLAN['expected'][i-61] if group=='play' else -1
            yield dict(id=i,q=q,group=group,expected=expected,kind=kind)


CASES=list(cases())


def jobs():
    for t in (1,2):
        for c in sorted(CASES,key=lambda c:sha256(f"14/{t}/{c['id']}".encode()).digest()):
            pos=CASES.index(c)
            arms=['auto'] if pos>=16 else (['base','auto'] if (pos+t)%2 else ['auto','base'])
            for arm in arms:
                yield t,arm,c


def frames(arm,c):
    return rt0.update(dict(mode=arm)),rt0.user(c),dict(type='response.create')


def inputs():
    for t,arm,c in jobs():
        obj=[t,arm,c['id'],*frames(arm,c)]
        yield sha256(json.dumps(obj,ensure_ascii=False,sort_keys=True).encode()).hexdigest()


def score(calls,body,done,completed):
    r=dict(route=-1,error=0,kind=-1,length=0)
    if not completed:
        return dict(r,error=1)
    if not calls:
        return dict(r,route=0) if body and not done else dict(r,error=1)
    if len(calls)!=1 or done!=1:
        return dict(r,error=3)
    call=calls[0]
    p=rt0.rb.Parser()
    p.feed(dict(content='x' if body else '',tool_calls=[dict(index=0,id=call.get('call_id'),
           type='function',function=dict(name=call.get('name'),arguments=call.get('arguments')))]),1)
    result=p.finish('tool_calls')
    return {k:result[k] for k in r}


if __name__=='__main__':
    print(*inputs(),sep='\n')
