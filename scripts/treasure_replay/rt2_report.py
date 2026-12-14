"""RT-2 offline strict scoring and separate output-format sensitivity analysis."""
from collections import Counter
import json
import rt2_input as rt
from replay import checked,require,decode,percentiles
from unseen import correct

FROZEN='7d951cc475c8bb9e65ff22c39370136bd552bfb7615de1489e066ccaf98ccf54'
ARCHIVE='d9d1c22738c05ec12af5b913221c8e5e2c1604811a382745b987fbb28d2c8537'


def read():
    for name,digest in [('frozen',FROZEN),('archive',ARCHIVE)]:
        manifest=checked((rt.ROOT/(name+'.sha256')).read_bytes(),digest)
        for line in manifest.splitlines():
            code,path=line.split()
            checked((rt.ROOT/path).read_bytes(),code)
    require(list(rt.inputs())==(rt.ROOT/'inputs.txt').read_text().splitlines(),'inputs')
    jobs=list(rt.jobs())
    require([f'{t} {i}' for t,i,_ in jobs]==(rt.ROOT/'events.txt').read_text().splitlines(),'events')
    rows=list(map(json.loads,(rt.ROOT/'results.jsonl').read_text().splitlines()))
    require(len(rows)==len(jobs)==rt.PLAN['calls'],'count')
    for (t,i,_),r in zip(jobs,rows):
        require((t,i)==(r['turn'],r['case']),'order')
        require(all(0<r[k]<=30000 for k in ('ms','ack','connect')),'time')
        require(r['first'] is None or 0<=r['first']<=r['ms'],'first content')
        require(r['error'] in (*range(10),11),'response')
        if not r['error'] or 'action' in r:
            decode([1,2,3,4,5],r['action'],r['slots'])
        if None not in (r['prompt'],r['tokens']):
            require(0<r['prompt']<=r['tokens'],'usage')
    return rows


def score(rows,relaxed=False):
    jobs=rt.hard.jobs()
    require(len(rows)==len(jobs),'size')
    out=dict(scores=[0]*5,valid=[0]*5,errors={},semantic_misses=[],outside=[],
             extra_clarify=[],context_first=0,named=[0]*3,actions=[[] for _ in range(5)])
    for r,(i,g,targets,_) in zip(rows,jobs):
        require(i==r['case'],'case')
        if r['error'] and not (relaxed and 'action' in r):
            out['errors'][i]=r['error']
            continue
        op,ids=r['action'],r['slots']
        out['valid'][g]+=1
        out['actions'][g].append(op)
        if g==3:
            out['outside'].append(op)
        if g!=4 and op==2:
            out['extra_clarify'].append(i)
        if g==2 and op==1 and ids[:1]==targets:
            out['context_first']+=1
        if correct(g,targets,op,ids):
            out['scores'][g]+=1
            if g==0:
                out['named'][(i-1)//5%3]+=1
        else:
            out['semantic_misses'].append(i)
    out['actions']=[[ops.count(i) for i in range(3)] for ops in out['actions']]
    out['outside']=dict(Counter(out['outside']))
    out['total']=sum(out['scores'])
    out['passed']=all(x>=y for x,y in zip(out['scores'],rt.PLAN['minimum']))
    out['misses']=sorted(set(out['semantic_misses'])|set(out['errors']))
    return out


def report():
    rows=read()
    out={}
    picks=[]
    for t in (1,2):
        seq=[r for r in rows if r['turn']==t]
        run=dict(strict=score(seq),diagnostic=score(seq,True))
        for k in ('first','ms','ack','connect'):
            vals=[r[k] for r in seq if r[k] is not None]
            run[k]=percentiles(vals) if vals else None
            run[k+'_n']=len(vals)
        run['cold']=percentiles([r['connect']+r['ack']+r['ms'] for r in seq])
        for k in ('tokens','prompt'):
            run[k]=sum(r[k] for r in seq) if all(r[k] is not None for r in seq) else None
        out[str(t)]=run
        picks.append({r['case']:(r['action'],sorted(r['slots']) if r['action']==2 else r['slots'])
                      for r in seq if not r['error']})
    shared=set(picks[0])&set(picks[1])
    out['both_valid']=len(shared)
    out['same']=sum(picks[0][i]==picks[1][i] for i in shared)
    out['repeat_miss']=sorted(set(out['1']['strict']['misses'])&set(out['2']['strict']['misses']))
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
