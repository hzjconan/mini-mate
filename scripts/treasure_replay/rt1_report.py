"""Realtime natural routing diagnostics. Keep tool agreement separate from experience."""
import json
from replay import checked,require,percentiles
import rt1_input as trial

FROZEN='1c019a8f96891fbdcc595833ca3981cf7d14fe21118706b640da5b36613532b7'
ARCHIVE='f26f929e22f5cc1b62213d046045c7f204815d5c5e3455bdd87157851a3c923f'


def read():
    for name,code in [('frozen',FROZEN),('archive',ARCHIVE)]:
        manifest=checked((trial.ROOT/(name+'.sha256')).read_bytes(),code)
        for line in manifest.splitlines():
            digest,path=line.split()
            checked((trial.ROOT/path).read_bytes(),digest)
    require(list(trial.inputs())==(trial.ROOT/'inputs.txt').read_text().splitlines(),'inputs')
    rows=list(map(json.loads,(trial.ROOT/'results.jsonl').read_text().splitlines()))
    jobs=list(trial.jobs())
    require(len(rows)==len(jobs)==trial.PLAN['calls'],'budget')
    require((trial.ROOT/'events.txt').read_text().splitlines()==
            [f"{t} {k} {c['id']}" for t,k,c in jobs],'events')
    data={}
    for r,(t,k,c) in zip(rows,jobs):
        require((r['t'],r['arm'],r['id'])==(t,k,c['id']),'order')
        require(0<r['ack']<=30000 and 0<r['ms']<=30000,'timing')
        require(all(r[x] is None or 0<=r[x]<=r['ms'] for x in
                    ('first','sentence','tool','args_done')),'latency')
        require(r['mixed']==int(r['calls']>0 and r['body']),'mixed')
        require((r['error']==0)==(r['route']>=0),'protocol')
        if r['route']>=0:
            require(r['completed'] and r['route']==r['name'] and
                    r['calls']==r['done_events']==int(r['route']!=0)
                    and r['body']==int(r['route']==0),'route')
        require((r['route']==2)==(r['kind'] in range(5)),'kind')
        data[t,k,c['id']]=r
    return data


def quant(xs):
    return percentiles(xs) if xs else None


def timing(rows):
    result=dict(n=len(rows))
    for key in ('first','sentence','ms','tool','args_done','ack'):
        vals=[r[key] for r in rows if r[key] is not None]
        result[key]=quant(vals)
        result[key+'_n']=len(vals)
    for key in ('tokens','prompt'):
        vals=[r[key] for r in rows]
        result[key]=sum(vals) if None not in vals else None
    return result


def summary(rows,cs):
    def ids(pred):
        return [r['id'] for r in rows if pred(r)]
    def mismatch(r):
        c=cs[r['id']]
        return c['expected']==r['route']==2 and c['kind']!=r['kind']
    return dict(strict=ids(lambda r:r['route']==cs[r['id']]['expected'] and not mismatch(r)),
                mismatch=ids(mismatch),attempt=ids(lambda r:r['tool'] is not None),
                direct=ids(lambda r:r['route']==0),recall=ids(lambda r:r['route']==1),
                play=ids(lambda r:r['route']==2),mixed=ids(lambda r:r['mixed']),
                length_fail=ids(lambda r:r['route']==1 and not r['length']),
                internal=ids(lambda r:r['internal']),
                errors={r['id']:r['error'] for r in rows if r['error']},
                timing=timing(rows))


def compare(pairs):
    valid=[(a,b) for a,b in pairs if a['route']==b['route']==0
           and a['first'] is not None and b['first'] is not None]
    return dict(planned=len(pairs),ids=[a['id'] for a,b in valid],
                base=timing([a for a,b in valid]),auto=timing([b for a,b in valid]),
                delta=quant([b['first']-a['first'] for a,b in valid]),
                slower=sum(b['first']>a['first'] for a,b in valid))


def report():
    data=read()
    cs={c['id']:c for c in trial.CASES}
    groups=dict(trial.PLAN['groups'])
    groups.update(all=list(cs),negative=[i for i,c in cs.items() if c['expected']==0])
    out={}
    for t in (1,2):
        for group,ids in groups.items():
            out[f'{t}/{group}']=summary([data[t,'auto',i] for i in ids],cs)
        for label,ids in [('chat',groups['chat']),('paired',groups['chat']+groups['incidental'])]:
            pairs=[(data[t,'base',i],data[t,'auto',i]) for i in ids]
            out[f'{t}/compare_{label}']=compare(pairs)
    out['changed']=[i for i in cs if any(data[1,'auto',i][x]!=data[2,'auto',i][x] for x in ('route','kind'))]
    out['all']=timing(list(data.values()))
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
