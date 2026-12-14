"""M1 offline replay from paired numeric observations and frozen requests."""
import json
from replay import checked,percentiles,require
import merged_input as m

FROZEN='72623068b437b2025e724788ed7516483eef6bc05f9f78caa0d27410901fb82f'
ARCHIVE='dc154476e3f2be8fad3c0b4469f371145f8ea4fef7dd69f6b956455bd4c7df97'


def read():
    for name,digest in [('frozen',FROZEN),('archive',ARCHIVE)]:
        lines=checked((m.ROOT/(name+'.sha256')).read_bytes(),digest)
        for line in lines.splitlines():
            code,path=line.split()
            checked((m.ROOT/path).read_bytes(),code)
    require(list(m.inputs())==(m.ROOT/'inputs.txt').read_text().splitlines(),'frames')
    jobs=list(m.jobs())
    require([f'{t} {n} {a}' for t,n,a in jobs]==(m.ROOT/'events.txt').read_text().splitlines(),'events')
    rows=list(map(json.loads,(m.ROOT/'results.jsonl').read_text().splitlines()))
    require(len(rows)==len(jobs)==160,'count')
    for r,(t,n,a) in zip(rows,jobs):
        require((r['t'],r['id'],r['a'])==(t,n,a),'order')
        require(all(type(r[k])==int and r[k]>=0 for k in ('prompt','tokens','ms')),'metric')
        require(r['cached'] is None or 0<=r['cached']<=r['prompt'],'cache')
        if r['error'] or not r['valid']:
            continue
        items=[dict(zip(m.FIELDS,x)) for x in r['pred']]
        check=m.score(n-1,a,dict(summary='ok',facts=[],obsolete=[],treasures=items))
        require(all(check[k]==r[k] for k in ('valid','pred','exact','flex','extra','false_author')),'selection')
    return rows


def summarize(rows):
    def ids(test):
        return sorted(r['id'] for r in rows if test(r))

    def count(field,lo,hi):
        return sum(r.get(field,0) for r in rows if lo<=r['id']<=hi)

    prompt=sum(r['prompt'] for r in rows)
    tokens=sum(r['tokens'] for r in rows)
    gross=(prompt*.8+tokens*2.7)/1e6
    cached=sum(r['cached'] for r in rows) if all(r['cached'] is not None for r in rows) else None
    out=dict(n=len(rows),summary=count('summary',1,40),
             topic=count('topic',1,40),topic_misses=ids(lambda r:not r.get('topic')),
             clean=count('clean_fact',25,40),facts=count('fact',25,40),
             plain=count('fact',25,32),mixed=count('fact',33,40),
             added=count('fact',25,28)+count('fact',33,36),
             update=count('fact',29,30)+count('fact',37,38),
             obsolete=count('fact',31,32)+count('fact',39,40),
             fact_miss=ids(lambda r:r['id']>24 and not r.get('fact')),
             noisy=ids(lambda r:r['id']>24 and not r.get('clean_fact')),
             w1facts=ids(lambda r:r['id']<=24 and r.get('facts')),
             invalid=ids(lambda r:not r.get('valid') or not r.get('summary')),
             ms=percentiles([r['ms'] for r in rows]),prompt=prompt,tokens=tokens,
             gross=round(gross,8),cached=cached,
             net=round(gross-.7*cached/1e6,8) if cached is not None else None)
    for field in ('fiction','conflict','denied_summary','denied_fact','extra','false_author'):
        out[field]=ids(lambda r:r.get(field))
    if rows[0]['a']:
        out.update(strict=count('exact',1,12),flex=count('flex',1,12),mixed_story=count('exact',33,40),
                   reject=count('exact',13,32),misses=ids(lambda r:not r.get('flex')))
    return out


def pairs(rows,field,lo=1,hi=40):
    by={(r['t'],r['id'],r['a']):r.get(field,0) for r in rows if lo<=r['id']<=hi}
    return [[t,n] for (t,n,a),v in sorted(by.items()) if not a and v>by[t,n,1]]


if __name__=='__main__':
    rows=read()
    for a in (0,1):
        for t in (1,2,0):
            group=[r for r in rows if r['a']==a and (not t or r['t']==t)]
            print(a,t,json.dumps(summarize(group),sort_keys=True))
    print('baseline only',pairs(rows,'topic'),pairs(rows,'fact',25))
