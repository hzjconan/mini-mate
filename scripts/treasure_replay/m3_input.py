"""M3: offline, frozen final-memory boolean signal comparison."""
import json
from hashlib import sha256
from pathlib import Path
import merged_input as old
from replay import require

ROOT=Path(__file__).parent/'m3'
MODEL=old.MODEL
RULE=(ROOT/'rule.txt').read_text().strip()
FIELD='mayContainTreasure'
GROUPS=dict(share=range(1,13),mixed=range(33,41),new=range(53,61),
            facts=range(25,33),chat=range(41,53),unfinished=range(13,16),
            other=(16,17,18,22,23,24),blocked=(19,20,21))
POS=set(GROUPS['share'])|set(GROUPS['mixed'])|set(GROUPS['new'])
DAILY=set(GROUPS['facts'])|set(GROUPS['chat'])


def extras():
    for line in (ROOT/'extra.txt').read_text().splitlines():
        parts=line.split('|')
        require(len(parts)%2==0,'turns')
        turns=[f'#{n} 用户（语气：unknown）：{q}\n#{n} 助手：{a}'
               for n,(q,a) in enumerate(zip(parts[::2],parts[1::2]),1)]
        yield '【已知事实】\n\n\n【对话记录】\n'+'\n'.join(turns)


USERS=old.SNAP['users']+list(extras())


def request(i,a):
    req=old.request(i if i<40 else 0,0)
    req['messages'][1]['content']=USERS[i]
    if a:
        req['messages'][0]['content']+='\n'+RULE
        schema=req['response_format']['json_schema']['schema']
        schema['properties'][FIELD]=dict(type='boolean')
        schema['required'].append(FIELD)
    return req


def jobs():
    for t in (1,2):
        for i in sorted(range(60),key=lambda j:sha256(f'14/m3/{t}/{j}'.encode()).digest()):
            for a in ((i+t)%2,1-(i+t)%2):
                yield t,i+1,a


def encode(i,a):
    return json.dumps(request(i,a),ensure_ascii=False,sort_keys=True).encode()


def inputs():
    for t,n,a in jobs():
        yield f'{t} {n} {a} {sha256(encode(n-1,a)).hexdigest()}'


def score(i,a,obj):
    signals=old.score(i if i<40 else 0,0,obj)
    metrics={k:signals[k] for k in ('summary','length','facts','obsolete','conflict')}
    if i<40:
        metrics.update({k:signals[k] for k in ('topic','fact','clean_fact','fiction','denied_summary','denied_fact')})
    valid=type(obj.get(FIELD))==bool if a else FIELD not in obj
    return dict(metrics,valid=int(valid),gate=int(obj[FIELD]) if valid and a else None)


if __name__=='__main__':
    print(*inputs(),sep='\n')
