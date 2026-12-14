"""Synthetic source-span selection for offline W1 replay."""
from hashlib import sha256
import json
from pathlib import Path
from replay import require

ROOT=Path(__file__).parent/'share'
PROMPT=(ROOT/'prompt.txt').read_text().strip()
PLAN=json.loads((ROOT/'plan.json').read_text())


def cases():
    for line in (ROOT/'cases.txt').read_text().splitlines():
        kind,ids,answer,author,*lines=line.split('|')
        gold=[int(kind),[int(x) for x in ids.split(',') if x],int(answer),int(author)]
        yield gold,[[i,'用户' if i%2 else '小瓜',s] for i,s in enumerate(lines,1)]


CASES=list(cases())


def jobs():
    for t in (1,2):
        for i in sorted(range(24),key=lambda n:sha256(f'14/w1/{t}/{n}'.encode()).digest()):
            yield t,i


def request(i):
    return dict(PLAN,messages=[dict(role='system',content=PROMPT),
                               dict(role='user',content=json.dumps(CASES[i][1],ensure_ascii=False))])


def encode(i):
    return json.dumps(request(i),ensure_ascii=False,sort_keys=True).encode()


def unique(pairs):
    require(len(dict(pairs))==len(pairs),'duplicate')
    return dict(pairs)


def parse(i,text):
    obj=json.loads(text,object_pairs_hook=unique)
    require(isinstance(obj,dict) and set(obj)=={'kind','body','answer','original'},'keys')
    k,b,a,o=[obj[key] for key in ('kind','body','answer','original')]
    require(type(b)==list and all(type(x)==int for x in [k,a,o]+b),'type')
    require(k in range(5) and o in (0,1) and 0<=a<=len(CASES[i][1]),'range')
    require(b==sorted(set(b)) and all(1<=n<=len(CASES[i][1]) for n in b),'body')
    require(bool(b)==bool(k) and (k or not o) and bool(a)==(k in (3,4)) and a not in b,'shape')
    return [k,b,a,o]


def score(i,pred):
    gold,dialog=CASES[i]
    k,b,a,o=pred
    indices=b+([a] if a else [])
    return {key:int(value) for key,value in dict(
        exact=pred==gold,accepted=k>0,false_save=k>0 and gold[0]==0,
        assistant=any(dialog[n-1][1]=='小瓜' for n in indices),
        false_author=o>gold[3],kind=k==gold[0],body=b==gold[1],
        answer=a==gold[2],author=o==gold[3]).items()}


if __name__=='__main__':
    for t,i in jobs():
        print(t,i+1,sha256(encode(i)).hexdigest())
