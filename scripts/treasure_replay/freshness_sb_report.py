"""Within-arm lexical recurrence on independent openings. No response text."""
from collections import defaultdict
import json
from replay import checked,percentiles,require
from freshness_report import timing
from rt4_report import summarize
import freshness_sb_input as trial

FROZEN='a1072a8b30c630a7a23edddc54737d373851ec647642130b6d7b045c229af095'
ARCHIVE='8766e72a3a64deee3bdf426126b7d0fa65dbfa047e4894340a8d6ed03865dc28'


def read(trial=trial,frozen=FROZEN,archive=ARCHIVE):
    for name,digest in [('frozen',frozen),('archive',archive)]:
        manifest=checked((trial.ROOT/(name+'.sha256')).read_bytes(),digest)
        for line in manifest.splitlines():
            code,path=line.split()
            checked((trial.ROOT/path).read_bytes(),code)
    jobs=list(trial.jobs())
    require(list(trial.inputs())==(trial.ROOT/'inputs.txt').read_text().splitlines(),'inputs')
    require([f'{t} {i} {k}' for t,i,k,_ in jobs]==(trial.ROOT/'events.txt').read_text().splitlines(),'events')
    rows=list(map(json.loads,(trial.ROOT/'results.jsonl').read_text().splitlines()))
    require(len(rows)==len(jobs)==trial.PLAN['calls'],'count')
    prior=defaultdict(list)
    for r,(t,i,k,q) in zip(rows,jobs):
        require((t,i,k)==(r['turn'],r['case'],r['arm']),'order')
        require(all(0<r[x]<=30000 for x in ('connect','ack','ms')),'time')
        require(all(r[x] is None or 0<=r[x]<=r['ms'] for x in ('first','raw','sentence')),'stream')
        require(r['usable']==int(bool(r['completed'] and r['chars']))==int(bool(r['group'])),'usable')
        require(len(r['pairs'])==(len(prior[k]) if r['usable'] else 0),'count')
        if not r['usable']:
            continue
        exact=[]
        for n,(p,(j,run,end,start)) in enumerate(zip(prior[k],r['pairs']),1):
            require(0<=j<=1000 and 0<=end<=run<=min(p['chars'],r['chars']) and 0<=start<=run,'scores')
            if run==p['chars']==r['chars']:
                require(start==end==run and j==1000,'exact')
                exact.append(n)
        require(r['group']==(exact or [len(prior[k])+1])[0],'group')
        prior[k].append(r)
    return rows


def summary(rows,turn=None,mode='all'):
    valid=[]
    pairs=[]
    sizes={}
    info=[]
    coverage=exact=0
    for n,r in enumerate(rows,1):
        include=turn is None or r['turn']==turn
        if mode in ('fixed','varied'):
            include=include and r['case']%2==int(mode=='varied')
        if include:
            info.append(r)
        if not r['usable']:
            continue
        for (m,old,keep),scores in zip(valid,r['pairs']):
            if not (keep and include):
                continue
            if mode=='cross' and (r['case']-old['case'])%2==0:
                continue
            pairs.append((m,n,scores))
            exact+=int(r['group']==old['group'])
            shorter=min(r['chars'],old['chars'])
            coverage+=int(scores[1]>=16 and scores[1]*10>=shorter*7)
        valid.append((n,r,include))
        if include:
            sizes[n]=r['group']
    metrics=summarize(pairs)
    positions=list(sizes)
    recent=[n for j,n in enumerate(positions) if any(
            x in positions[max(0,j-3):j] and y==n for x,y,_ in metrics['hits'])]
    out=dict(pairs=metrics,coverage70=coverage,exact_pairs=exact)
    if mode!='cross':
        out.update(n=len(info),usable=len(sizes),unique=len(set(sizes.values())),
                   recent=recent,timing=timing(info),ack=percentiles([r['ack'] for r in info]),
                   short=sum(0<r['chars']<12 for r in info))
        for k in ('refusal','mention','command'):
            out[k]=sum(r[k] for r in info)
    return out


def report():
    rows=read()
    out=dict(human='pending',reconnects=sum(r['reconnect'] for r in rows))
    arms={k:[r for r in rows if r['arm']==k] for k in 'AB'}
    for k,rs in arms.items():
        out[k]=summary(rs)
        # Exploratory: any similar wording in a rolling window of three, including current.
        for t in (1,2):
            hits=set((i,j) for i,j,_ in out[k]['pairs']['hits'])
            order=[n for n,r in enumerate(rs,1) if r['turn']==t and r['usable']]
            out[f'{t}/{k}/windows']=[
                n+1 for n,(a,b,c) in enumerate(zip(order,order[1:],order[2:]))
                if (a,b) in hits or (a,c) in hits or (b,c) in hits]
        for t in (1,2):
            for mode in ('all','fixed','varied','cross'):
                out[f'{t}/{k}/{mode}']=summary(rs,t,mode)
    for t in (1,2):
        pairs=[(a,b) for a,b in zip(arms['A'],arms['B'])
               if a['turn']==t and a['usable'] and b['usable']]
        require(all((a['turn'],a['case'])==(b['turn'],b['case']) for a,b in pairs),'pair')
        out[f'{t}/delta']={}
        for field in ('chars','first','sentence','ms','prompt','tokens'):
            values=[b[field]-a[field] for a,b in pairs if None not in (a[field],b[field])]
            out[f'{t}/delta'][field]=percentiles(values) if values else None
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
