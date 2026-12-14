"""Frozen S-A realtime text frames, excluding credentials and host."""
from hashlib import sha256
import json
from pathlib import Path

ROOT=Path(__file__).parent/'freshness_rt'
PLAN=json.loads((ROOT/'plan.json').read_text())
SESSION=json.loads((ROOT/'session.json').read_text())


def jobs():
    for t in range(1,PLAN['rounds']+1):
        for s in range(1,PLAN['sessions']+1):
            for i in range(1,PLAN['turns']+1):
                yield t,s,i


def frames(i):
    content=[dict(type='input_text',text=PLAN['user'][int(i>1)])]
    return (dict(type='conversation.item.create',item=dict(type='message',role='user',content=content)),
            dict(type='response.create'))


def inputs():
    for t,s,i in jobs():
        data=[t,s,i,SESSION if i==1 else None,*frames(i)]
        yield sha256(json.dumps(data,ensure_ascii=False,sort_keys=True).encode()).hexdigest()


if __name__=='__main__':
    print(*inputs(),sep='\n')
