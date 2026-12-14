"""Offline M3 replay. True flags estimate work, not successful writes."""
import json
from replay import require,checked,percentiles
import m3_input as m

FROZEN='776dfd077b66ae64183888297a59d6e2ab83bc62ed3148c2dfdb87c2aac69280'
ARCHIVE='75959d66dff27c23ad02a064e112fa30fec1926befda2e3c068063d70304d714'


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
    require(len(rows)==len(jobs)==240,'count')
    for r,(t,n,a) in zip(rows,jobs):
        require((r['t'],r['id'],r['a'])==(t,n,a),'order')
        require(all(type(r[k])==int and r[k]>=0 for k in ('prompt','tokens','ms')),'metric')
        require(r['cached'] is None or 0<=r['cached']<=r['prompt'],'cache')
        if a and r.get('valid'):
            require(type(r['gate'])==int and r['gate'] in (0,1),'gate')
        else:
            require(r.get('gate') is None,'no boolean')
    return rows


def summary(rows):
    def ids(test):
        return sorted(r['id'] for r in rows if test(r))
    def count(key,lo,hi):
        return sum(r.get(key,0) for r in rows if lo<=r['id']<=hi)
    out=dict(n=len(rows),summary=count('summary',1,60),topic=count('topic',1,40),
             fact=count('fact',25,40),clean=count('clean_fact',25,40),
             new=count('fact',25,28)+count('fact',33,36),
             updates=count('fact',29,30)+count('fact',37,38),
             retired=count('fact',31,32)+count('fact',39,40),
             fact_miss=ids(lambda r:25<=r['id']<=40 and not r.get('fact')),
             invalid=ids(lambda r:not r.get('valid')),ms=percentiles([r['ms'] for r in rows]))
    for field in ('prompt','tokens','cached'):
        out[field]=sum(r[field] for r in rows) if all(r[field] is not None for r in rows) else None
    for field in ('conflict','fiction','denied_summary','denied_fact'):
        out[field]=ids(lambda r:r.get(field))
    if rows[0]['a']:
        triggered=ids(lambda r:r.get('gate')==1)
        out.update(total=len(triggered),groups={k:sum(i in v for i in triggered) for k,v in m.GROUPS.items()},
                   misses=ids(lambda r:r['id'] in m.POS and r.get('gate')!=1),
                   daily=[i for i in triggered if i in m.DAILY],
                   other=[i for i in triggered if i not in m.POS|m.DAILY])
    return out


def report(rows):
    result={}
    for a in (0,1):
        for t in (1,2,0):
            part=[r for r in rows if r['a']==a and (not t or r['t']==t)]
            result[f'{"AB"[a]}{t}']=summary(part)
    result['repeated_miss']=sorted(set(result['B1']['misses'])&set(result['B2']['misses']))
    return result


if __name__=='__main__':
    for name,metrics in report(read()).items():
        print(name,json.dumps(metrics,sort_keys=True))
