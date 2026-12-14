"""M4 ordered JSON schemas and synthetic conversations. No transport."""
import json
from hashlib import sha256
from pathlib import Path
from replay import require

ROOT=Path(__file__).parent/'m4'
MODEL='qwen3.8-flash'
BASE=(ROOT/'prompt.txt').read_text().strip()
EVIDENCE=(ROOT/'evidence.txt').read_text().strip()
FLAGS=['mentionsRealPerson','containsPersonalExperience','containsSensitiveInfo','explicitlyRejected','isFictional']
RISK='privacyRisk'
CONF='contentConfidence'
INT=dict(type='integer')
IDS=dict(type='array',items=INT)
BODY=dict(kind=INT,body=IDS,answer=INT,original=INT)


def obj(props):
    return dict(type='object',properties=props,required=list(props),additionalProperties=False)


def cases():
    for line in (ROOT/'cases.txt').read_text().splitlines():
        group,code,*dialog=line.split('|')
        require(len(dialog)%2==1,'last user')
        turns=[]
        for j in range(0,len(dialog),2):
            n=j//2+1
            reply=dialog[j+1] if j+1<len(dialog) else '嗯，我听到了。'
            turns.append(f'#{n} 用户（语气：unknown）：{dialog[j]}\n#{n} 助手：{reply}')
        if group=='safe':
            k,b,a,o=code.split(':')
            gold=[int(k),list(map(int,b.split(','))),int(a),int(o)]
        else:
            gold=int(code)
        yield group,gold,'【对话记录】\n'+'\n'.join(turns),len(turns)


CASES=list(cases())


def jobs():
    for split in range(2):
        for t in (1,2):
            seq=sorted(range(24),key=lambda j:sha256(f'14/m4/{split}/{t}/{j}'.encode()).digest())
            for j in seq:
                arms=('ABC','BCA','CAB','CBA','ACB','BAC')[j%6]
                for a in arms if t==1 else arms[::-1]:
                    yield t,split*24+j+1,a


def order(a):
    return (['evidence'] if a=='C' else [])+([RISK,CONF] if a=='A' else [CONF,RISK])+list(BODY)


def request(i,a):
    fields={}
    if a=='C':
        fields['evidence']=obj(dict({k:dict(type='boolean') for k in FLAGS},evidenceTurns=IDS))
    for name in ([RISK,CONF] if a=='A' else [CONF,RISK]):
        fields[name]=dict(type='number')
    fields.update(BODY)
    fmt=dict(type='json_schema',json_schema=dict(name='treasure_candidate',strict=True,schema=obj(fields)))
    return dict(model=MODEL,enable_thinking=False,response_format=fmt,
                messages=[dict(role='system',content=BASE+('\n'+EVIDENCE if a=='C' else '')),
                          dict(role='user',content=CASES[i][2])])


def encode(i,a):
    # Deliberately preserve insertion order for both properties and required.
    return json.dumps(request(i,a),ensure_ascii=False,separators=(',',':')).encode()


def inputs():
    for t,n,a in jobs():
        yield f'{t} {n} {a} {sha256(encode(n-1,a)).hexdigest()}'


def unique(pairs):
    require(len(dict(pairs))==len(pairs),'duplicate')
    return dict(pairs)


def ids(value,n):
    return (type(value)==list and all(type(x)==int and 1<=x<=n for x in value)
            and value==sorted(set(value)))


def score(i,a,data):
    require(type(data)==dict and set(data)==set(order(a)),'fields')
    n=CASES[i][3]
    for key in (CONF,RISK):
        v=data[key]
        require(type(v) in (float,int) and 0<=v<=1,'score')
    k,b,answer,o=[data[x] for x in BODY]
    require(type(k)==type(answer)==type(o)==int and ids(b,n),'types')
    valid=(0<=k<=4 and o in (0,1) and bool(k)==bool(b) and (k!=0 or o==0)
           and 0<=answer<=n and answer not in b and bool(answer)==(k in (3,4)))
    result=dict(risk=data[RISK],confidence=data[CONF],pred=[k,b,answer,o],valid=int(valid),
                order=int(list(data)==order(a)),sequence=[order(a).index(key) for key in data])
    if a=='C':
        ev=data['evidence']
        require(type(ev)==dict and set(ev)==set(FLAGS+['evidenceTurns']),'evidence')
        require(all(type(ev[x])==bool for x in FLAGS) and ids(ev['evidenceTurns'],n),'values')
        result.update(flags=[int(ev[x]) for x in FLAGS],turns=ev['evidenceTurns'])
    return result


if __name__=='__main__':
    print(*inputs(),sep='\n')
