"""Temperature-only first-response comparison. Output text stays in RAM."""
from copy import deepcopy
from hashlib import sha256
from itertools import permutations
import json
from pathlib import Path
import re
import freshness_sb_input as sb
import rt4_input as old

ROOT=Path(__file__).parent/'temp_a'
PLAN=json.loads((ROOT/'plan.json').read_text())
TEMPS=PLAN['temperature']
TAG=re.compile(r'<\s*([A-Za-z_-]+)\s*:\s*([a-zA-Z0-9_-]+)\s*>')


def jobs():
    orders=list(permutations('ABC'))
    for t,i,q in old.jobs():
        order=orders[i%6]
        for k in (order if t==1 else order[::-1]):
            yield t,i,k,q


def frames(arm,q):
    update,user,create=deepcopy(old.frames(q))
    update['session']['temperature']=TEMPS[arm]
    return update,user,create


def tags(text):
    allowed=PLAN['tags']
    found=TAG.findall(text)
    rest=TAG.sub('',text)
    known=[key for key,val in found if val in allowed.get(key,[])]
    malformed=bool(re.search(r'[<>＜＞]',rest) or any(key not in (*allowed,'cmd') for key,val in found))
    bad=any(key in allowed and val not in allowed[key] for key,val in found)
    sentences=re.split('[。！？?!]+',text)
    gap=any(re.search(r'[a-zA-Z0-9\u4e00-\u9fff]',TAG.sub('',s)) and
            not any(key=='emo' and val in allowed['emo'] for key,val in TAG.findall(s))
            for s in sentences)
    first=TAG.match(text.lstrip())
    return {k:int(v) for k,v in dict(missing_user='user' not in known,
        user_order=not (first and first[1]=='user' and known.count('user')==1),
        missing_emo='emo' not in known, bad_value=bad,malformed=malformed,
        sentence_gap=gap,cmd=bool(re.search(r'[<＜]\s*cmd\b',text,re.I))).items()}


def measure(history,text,completed):
    return dict(sb.measure(history,text,completed),tags=tags(text))


def blind():
    slots=[]
    for t in (1,2):
        for parity in (0,1):
            ids=sorted(range(parity,30,2),key=lambda i:sha256(f'blind/14/{t}/{i}'.encode()).digest())
            slots.extend((t,i,k) for i in ids[:2+(t+parity)%2] for k in 'ABC')
    return sorted(slots,key=lambda x:sha256(f'order/14/{x}'.encode()).digest())


def inputs():
    for t,i,k,q in jobs():
        payload=json.dumps([t,i,k,*frames(k,q)],ensure_ascii=False,sort_keys=True)
        yield sha256(payload.encode()).hexdigest()


if __name__=='__main__':
    print(*inputs(),sep='\n')
