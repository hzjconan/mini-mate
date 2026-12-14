"""Replay W1 comparison. Prices are gross RMB per million text tokens."""
import json
from replay import checked,require,percentiles
import share_bc_input as bc
import share_report as original

FROZEN='319fd5109ebee426aeffbe8656fd6280371e2eedf40bb9e8d55952d241598d9c'
ARCHIVE='fc0c9817a40136e3afcb58a0cc7d74db49dd9302a7a6b743d0aaec6ac3a132af'
PRICES={'A':(.8,2.7),'B':(.4,2.4),'C':(1.5,4.5)}


def verify(root,frozen,archive,inputs,jobs,stem):
    for name,digest in [('frozen',frozen),('archive',archive)]:
        manifest=checked((root/(name+'.sha256')).read_bytes(),digest)
        for line in manifest.splitlines():
            code,path=line.split()
            checked((root/path).read_bytes(),code)
    require(list(inputs)==(root/'inputs.txt').read_text().splitlines(),'frames')
    require([' '.join(map(str,x)) for x in jobs]==(root/(stem+'.txt')).read_text().splitlines(),'events')
    rows=list(map(json.loads,(root/(stem+'.jsonl')).read_text().splitlines()))
    require(len(rows)==len(jobs),'count')
    for row,key in zip(rows,jobs):
        require(tuple(row[k] for k in ('t','id','a')[:len(key)])==key,'order')
        require(all(type(row[k])==int and row[k]>=0 for k in ('ms','prompt','tokens')),'metric')
        if row['pred'] is not None:
            obj=dict(zip(('kind','body','answer','original'),row['pred']))
            require(bc.s.parse(row['id']-1,json.dumps(obj))==row['pred'],'prediction')
    return rows


def cost(rows,arm):
    totals=[sum(r[k] for r in rows) for k in ('prompt','tokens')]
    return dict(totals=totals,yuan=round(sum(n*p for n,p in zip(totals,PRICES[arm]))/1000000,8))


def read(arm):
    if arm=='A':
        return original.read()
    jobs=[(t,i+1) for t,i in bc.s.jobs()]
    rows=verify(bc.ROOT,FROZEN,ARCHIVE,bc.inputs(),jobs,arm.lower())
    for r in rows:
        require(r['error']==int(r['pred'] is None),'error')
    return rows


def report(arm):
    rows=read(arm)
    rounds=[]
    for t in (1,2):
        part=[r for r in rows if r['t']==t]
        summary=original.summary(part)
        summary.update(flexible=sum(bc.accept(r['id']-1,r['pred']) for r in part if r['id']<=12),
                       timing=percentiles([r['ms'] for r in part]))
        rounds.append(summary)
    return dict(rounds=rounds,ms=percentiles([r['ms'] for r in rows]),
                total=percentiles([r['ms']+r.get('setup',0) for r in rows]),**cost(rows,arm))


if __name__=='__main__':
    for arm in PRICES:
        print(arm,json.dumps(report(arm),sort_keys=True))
