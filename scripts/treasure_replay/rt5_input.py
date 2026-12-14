"""RT-5 rolling histories exist only in memory, never in offline output."""
from copy import deepcopy
from hashlib import sha256
import json
from os.path import commonprefix
from pathlib import Path
from freshness import clean,compare
import rt4_input as old
from replay import require

ROOT=Path(__file__).parent/'rt5'
PLAN=json.loads((ROOT/'plan.json').read_text())
RULE=(ROOT/'rule.txt').read_text().strip()


def jobs():
    order=sorted(old.VARIANTS,key=lambda q:sha256(('14/'+q).encode()).digest())
    for t in (1,2):
        for b in (1,2,3):
            for i in (-2,-1,0):
                yield t,b,i,'seed',old.FIXED
            for i in range(1,11):
                q=old.FIXED if (i+b)%2==0 else order[(b-1)*5+(i-1)//2]
                for arm in ('AB' if (i+t)%2==0 else 'BA'):
                    yield t,b,i,arm,q


def cue(s):
    return s if len(s)<=18 else s[:8]+'…'+s[-10:]


def frames(arm,q,shared):
    update,user,create=deepcopy(old.frames(q))
    update['session']['instructions']+='\n\n'+RULE
    if arm=='B':
        require(len(shared)==3,'recent history')
        update['session']['instructions']+='\n近期内容片段：'+json.dumps(
            [cue(x) for x in shared],ensure_ascii=False)
    return update,user,create


def scores(body,history):
    return [v+[len(commonprefix([body,old_text])),int(body==old_text)]
            for old_text,v in zip(history,compare(body,history))]


def measure(text,completed,shared,shadow):
    body=clean(text)
    usable=bool(completed and body)
    return dict(completed=int(completed),usable=int(usable),chars=len(body),
                refusal=int(any(w in body for w in ('讲不出来','没有笑话','想不出','不会讲','没法讲','不能讲','讲不了'))),
                mention=int(any(w in body for w in ('近期内容','刚讲过','避免重复','最近讲过','之前讲过','避重'))),
                command=int('<cmd:' in text),
                shared=scores(body,shared) if usable else [],
                shadow=scores(body,shadow) if usable else [])


def inputs():
    for t,b,i,k,q in jobs():
        stub=['DYNAMIC1','DYNAMIC2','DYNAMIC3'] if k=='B' else []
        data=json.dumps([t,b,i,k,*frames(k,q,stub)],ensure_ascii=False,sort_keys=True)
        yield sha256(data.encode()).hexdigest()


if __name__=='__main__':
    print(*inputs(),sep='\n')
