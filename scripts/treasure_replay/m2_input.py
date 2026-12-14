"""M2, matched stories and user-message layout across four extraction conditions."""
import json
from hashlib import sha256
from pathlib import Path
import merged_input as base
from replay import require

MODEL=base.MODEL
ROOT=Path(__file__).parent/'m2'
INTRO=(ROOT/'independent.txt').read_text().strip()
ARMS='ABCD'


def jobs():
    for t in (1,2):
        order=sorted(range(8),key=lambda i:sha256(f'14/m2/{t}/{i}'.encode()).digest())
        for i in order:
            sequence=('ABDC','BCAD','CDBA','DACB')[i%4]
            for a in sequence if t==1 else sequence[::-1]:
                yield t,i+1,a


def props(req):
    return req['response_format']['json_schema']['schema']['properties']


def request(i,a):
    require(a in ARMS and 0<=i<8,'arm')
    req=base.request(32+i,1)
    if a in 'AC':
        user=req['messages'][1]
        pre,body=user['content'].split('【对话记录】\n')
        lines=body.split('\n')
        require(lines[0].startswith('#1 用户') and lines[1].startswith('#1 助手'),'turn one')
        rest='\n'.join(lines[2:]).replace('#2 ','#1 ').replace('#3 ','#2 ')
        user['content']=pre+'【对话记录】\n'+rest
    if a in 'AB':
        req['messages'][0]['content']=INTRO+'\n'+base.EXTRA[base.EXTRA.index('8. treasures'):]
        schema=req['response_format']['json_schema']['schema']
        schema['properties']={'treasures':props(req)['treasures']}
        schema['required']=['treasures']
    return req


def encode(i,a):
    return json.dumps(request(i,a),ensure_ascii=False,sort_keys=True).encode()


def inputs():
    for t,n,a in jobs():
        yield f'{t} {n} {a} {sha256(encode(n-1,a)).hexdigest()}'


def score(i,a,obj):
    target=2 if a in 'AC' else 3
    items=obj.get('treasures')
    valid=type(items)==list and all(base.valid_item(x,target) for x in items)
    pred=[[x[k] for k in base.FIELDS] for x in items] if valid else None
    out=dict(valid=int(valid),pred=pred,empty=int(pred==[]),
             hit=int(pred==[[2,[target],0,0]]),author=int(any(x[3] for x in pred or [])))
    if a in 'CD':
        metrics=base.score(32+i,1,obj)
        out.update({k:metrics[k] for k in ('summary','fiction','facts','obsolete','conflict')})
        if a=='D':
            out['clean_fact']=metrics['clean_fact']
    return out


if __name__=='__main__':
    print(*inputs(),sep='\n')
