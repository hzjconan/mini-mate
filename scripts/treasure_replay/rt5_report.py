"""Recompute paired lexical signals from numerical comparisons, without text."""
import json
from collections import defaultdict
from replay import checked,require,percentiles
from freshness_report import flag,timing
import rt5_input as trial

FROZEN='0ae7dd2c0b579b052c738666f7c39ccf7e8eb6f2850344b08a2ba511d734cc8e'
ARCHIVE='f610ad5c0fb7f70941f861aa138c80ad8c4597845e291108b1329628b8894cfc'


def flags(scores,lengths):
    require(len(scores)==len(lengths),'reference count')
    return dict(flag=any(flag(s[:3]) for s in scores),
                exact=any(s[4] for s in scores),
                high=any(s[0]>=750 for s in scores),
                suffix=any(s[2]>=8 for s in scores),
                prefix_only=any(j<500 and run>=16 and run==start and end<8
                                for j,run,end,start,_ in scores),
                cue=any(bool(s[4]) if n<=18 else s[3]>=8 and s[2]>=10
                        for s,n in zip(scores,lengths)))


def read():
    for name,digest in [('frozen',FROZEN),('archive',ARCHIVE)]:
        manifest=checked((trial.ROOT/(name+'.sha256')).read_bytes(),digest)
        for line in manifest.splitlines():
            code,path=line.split()
            checked((trial.ROOT/path).read_bytes(),code)
    jobs=list(trial.jobs())
    require(list(trial.inputs())==(trial.ROOT/'inputs.txt').read_text().splitlines(),'inputs')
    require([f'{t} {b} {i} {k}' for t,b,i,k,q in jobs]==
            (trial.ROOT/'events.txt').read_text().splitlines(),'events')
    rows=list(map(json.loads,(trial.ROOT/'results.jsonl').read_text().splitlines()))
    require(len(rows)==len(jobs)==trial.PLAN['calls'],'count')
    lengths=defaultdict(list)
    data={}
    for r,(t,b,i,k,q) in zip(rows,jobs):
        require((t,b,i,k)==(r['turn'],r['block'],r['case'],r['arm']),'order')
        require(r['usable']==int(bool(r['completed'] and r['chars']))==1,'status')
        require(all(0<r[f]<=30000 for f in ('connect','ack','ms')),'time')
        require(all(r[f] is None or 0<=r[f]<=r['ms'] for f in ('first','sentence','raw')),'latency')
        r['fixed']=q==trial.old.FIXED
        if k=='seed':
            require(not r['shadow'] and not r['shared'],'seed')
            for a in 'AB':
                lengths[t,b,a].append(r['chars'])
            data[t,b,i,k]=r
            continue
        common=lengths[t,b,'A'][i-1:i+2]
        own=lengths[t,b,k][:i+2]
        require(len(common)==3 and len(own)==i+2,'prior')
        for key,refs in [('shared',common),('shadow',own)]:
            require(len(r[key])==len(refs),'scores')
            for (j,run,end,start,e),n in zip(r[key],refs):
                require(0<=j<=1000 and 0<=end<=run<=min(r['chars'],n)
                        and 0<=start<=run and e==int(n==run==r['chars']),'score')
        if k=='A' or i==1:
            require(r['shared']==r['shadow'][-3:],'alignment')
        r['common']=flags(r['shared'],common)
        r['own']=flags(r['shadow'][-3:],own[-3:])
        lengths[t,b,k].append(r['chars'])
        data[t,b,i,k]=r
    return data


def summary(rows):
    out={key:{f:sum(bool(r[key][f]) for r in rows) for f in rows[0][key]}
         for key in ('common','own')}
    pairs=[s for r in rows for s in r['shadow'][3:]]
    out.update(n=len(rows),pairs=len(pairs),similar=sum(flag(s[:3]) for s in pairs),
               unique=sum(not any(s[4] for s in r['shadow'][3:]) for r in rows),
               short=sum(r['chars']<12 for r in rows),timing=timing(rows),
               ack=percentiles([r['ack'] for r in rows]))
    for key in ('refusal','mention','command'):
        out[key]=sum(r[key] for r in rows)
    return out


def report():
    data=read()
    out={'human':'pending','all':timing(list(data.values())),
         'reconnects':sum(r['reconnect'] for r in data.values())}
    for t in (1,2):
        slots=[(t,b,i) for b in (1,2,3) for i in range(1,11)]
        for k in 'AB':
            rows=[data[s+(k,)] for s in slots]
            out[f'{t}/{k}']=summary(rows)
            for b in (1,2,3):
                out[f'{t}/{k}/{b}']=summary([r for r in rows if r['block']==b])
            for fixed in (True,False):
                subset=[r for r in rows if r['fixed']==fixed]
                out[f'{t}/{k}/fixed={fixed}']=sum(r['common']['flag'] for r in subset)
        paired=defaultdict(list)
        for s in slots:
            a,b=[data[s+(k,)] for k in 'AB']
            label=('none','A','B','both')[a['common']['flag']+2*b['common']['flag']]
            paired[label].append(s[1:])
        out[f'{t}/pairs']=dict(paired)
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
