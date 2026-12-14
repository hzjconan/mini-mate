"""Replay frozen extraction pairs using numeric observations only."""
import json
from replay import checked,percentiles,require
import m2_input as m

FROZEN='8815190c3120aa376f6105f1d13feb60e6e5dc711df95f3a90e81b64045a4ce4'
ARCHIVE='94539c69f60c8a582d38828b666343d74f9bfe06caa48c4414a68044e6fc8c69'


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
    require(len(rows)==len(jobs)==64,'count')
    for r,(t,n,a) in zip(rows,jobs):
        require((r['t'],r['id'],r['a'])==(t,n,a),'order')
        require(all(type(r[k])==int and r[k]>=0 for k in ('ms','prompt','tokens')),'metric')
        require(r['cached'] is None or 0<=r['cached']<=r['prompt'],'cache')
        if r['error']:
            require(not r.get('hit'),'error')
            continue
        if r['pred'] is None:
            require(not (r['valid'] or r['hit'] or r['empty']),'invalid')
            continue
        items=[dict(zip(m.base.FIELDS,x)) for x in r['pred']]
        check=m.score(n-1,a,dict(summary='ok',facts=[],obsolete=[],treasures=items))
        require(check['valid'] and all(check[k]==r[k] for k in ('pred','hit','author','empty','valid')),'selection')
    return rows


def summary(rows):
    def ids(test):
        return sorted(r['id'] for r in rows if test(r))
    result=dict(hits=ids(lambda r:r.get('hit')),empty=ids(lambda r:r.get('empty')),
                invalid=ids(lambda r:not r.get('valid')),errors=ids(lambda r:r['error']),
                wrong=ids(lambda r:r.get('valid') and not (r['hit'] or r['empty'])),
                false_author=ids(lambda r:r.get('author')),ms=percentiles([r['ms'] for r in rows]))
    for k in ('prompt','cached','tokens','fiction','summary','clean_fact','conflict'):
        if all(r.get(k) is not None for r in rows):
            result[k]=sum(r[k] for r in rows)
    return result


def pairs(rows,x,y):
    hits={(r['id'],r['a']):r.get('hit',0) for r in rows}
    require(len(hits)==len(rows)==32,'one complete round')
    return dict(delta=sum(hits[i,x]-hits[i,y] for i in range(1,9)),
                x_only=[i for i in range(1,9) if hits[i,x]>hits[i,y]],
                y_only=[i for i in range(1,9) if hits[i,y]>hits[i,x]])


if __name__=='__main__':
    rows=read()
    for t in (1,2):
        part=[r for r in rows if r['t']==t]
        for a in m.ARMS:
            print(t,a,json.dumps(summary([r for r in part if r['a']==a]),sort_keys=True))
        for x,y in ('BD','AC','BA','DC'):
            print(t,x,y,json.dumps(pairs(part,x,y),sort_keys=True))
    for a in m.ARMS:
        print(a,json.dumps(summary([r for r in rows if r['a']==a]),sort_keys=True))
