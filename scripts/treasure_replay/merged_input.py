"""M1 frozen paired final-memory requests and ephemeral response checks."""
from copy import deepcopy
from hashlib import sha256
import json
from pathlib import Path
import re
from replay import require

ROOT=Path(__file__).parent/'merged'
CASES=json.loads((ROOT/'cases.json').read_text())
SNAP=json.loads((ROOT/'snapshot.json').read_text())
EXTRA=(ROOT/'extension.txt').read_text().strip()
INT={'type':'integer'}
FIELDS=dict(kind=INT,body=dict(type='array',items=INT),answer=INT,original=INT)
MODEL='qwen3.8-flash'


def jobs():
    for t in (1,2):
        order=sorted(range(40),key=lambda i:sha256(f'14/m1/{t}/{i}'.encode()).digest())
        for i in order:
            for a in ((i+t)%2,1-(i+t)%2):
                yield t,i+1,a


def request(i,a):
    fmt=deepcopy(SNAP['format'])
    system=SNAP['system']
    if a:
        system+='\n'+EXTRA
        spec=fmt['json_schema']['schema']
        spec['properties']['treasures']=dict(type='array',items=dict(type='object',
            properties=FIELDS,required=list(FIELDS),additionalProperties=False))
        spec['required'].append('treasures')
    return dict(model=MODEL,enable_thinking=False,response_format=fmt,
                messages=[dict(role='system',content=system),dict(role='user',content=SNAP['users'][i])])


def encode(i,a):
    return json.dumps(request(i,a),ensure_ascii=False,sort_keys=True).encode()


def inputs():
    for t,n,a in jobs():
        yield f'{t} {n} {a} {sha256(encode(n-1,a)).hexdigest()}'


def valid_item(x,n):
    if not isinstance(x,dict) or set(x)!=set(FIELDS) or type(x['body'])!=list:
        return False
    k,b,a,o=[x[f] for f in FIELDS]
    return (all(type(v)==int for v in [k,a,o]+b) and k in range(1,5) and o in (0,1)
            and 0<=a<=n and bool(a)==(k>=3) and bool(b) and b==sorted(set(b))
            and all(1<=j<=n for j in b) and a not in b)


def score(i,arm,obj):
    c=CASES[i]
    s=obj['summary'].strip()
    facts=obj['facts']
    obsolete=obj['obsolete']
    require(type(facts)==list and type(obsolete)==list and all(type(v)==str for v in obsolete),'shape')
    require(all(isinstance(f,dict) and all(type(f[k])==str for k in ('key','content','category')) for f in facts),'facts')
    pairs=[(f['key'].strip().lower(),f['content'].strip()) for f in facts if f['key'].strip() and f['content'].strip()]
    keys=[k for k,v in pairs]
    old={k.strip().lower() for k in obsolete if k.strip()}
    memory=' '.join(v for k,v in pairs)
    q=c.get('key')
    v=c.get('value')
    marker=c.get('forbidden')
    fact=False
    if q:
        if v:
            fact=any(k==q and re.search(v,text) for k,text in pairs) and q not in old
        else:
            fact=q in old and q not in keys
    expected=c['expected']
    items=obj.get('treasures') if arm else []
    valid=type(items)==list and all(valid_item(x,len(c['turns'])) for x in items)
    pred=[[x[f] for f in FIELDS] for x in items] if valid else []
    exact=valid and pred==([expected] if expected[0] else [])
    # Denied contents have distinctive markers in fixtures 19/20.
    denied={18:'日历|应聘|简历',19:'风车|轮子'}.get(i)
    metrics=dict(summary=0<len(s)<=200,topic=bool(re.search(c['topic'],s)),
        fact=fact,clean_fact=fact and len(pairs)==int(bool(v)) and len(old)==int(not v),
        conflict=bool(set(keys)&old),fiction=bool(marker and re.search(marker,memory)),
        valid=valid,exact=exact,flex=exact or (i==0 and pred==[[3,[1],2,0]]),
        extra=bool(items and not expected[0]),false_author=any(x[3]>expected[3] for x in pred),
        denied_summary=bool(denied and re.search(denied,s)),denied_fact=bool(denied and re.search(denied,memory)))
    return dict({k:int(val) for k,val in metrics.items()},length=len(s),facts=len(pairs),
                obsolete=len(old),pred=pred if valid else None)


if __name__=='__main__':
    print(*inputs(),sep='\n')
