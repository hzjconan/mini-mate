"""First replies only. Pair counts are descriptive and share observations."""
from collections import Counter,defaultdict
import json
from replay import checked,require
from freshness_report import flag,timing
import rt4_input as trial

FROZEN='9929adee0bbe6305717c6506bf3ef1f775d2badb615c34eb8d522e96f1f1008a'
ARCHIVE='a3154911263efeb7f13267983a8a47175848879bf54a5fd988dfc9e7d46c47d5'


def read():
    for name,digest in [('frozen',FROZEN),('archive',ARCHIVE)]:
        manifest=checked((trial.ROOT/(name+'.sha256')).read_bytes(),digest)
        for line in manifest.splitlines():
            code,path=line.split()
            checked((trial.ROOT/path).read_bytes(),code)
    jobs=list(trial.jobs())
    require(list(trial.inputs())==(trial.ROOT/'inputs.txt').read_text().splitlines(),'inputs')
    require([f'{t} {i}' for t,i,_ in jobs]==(trial.ROOT/'events.txt').read_text().splitlines(),'events')
    rows=list(map(json.loads,(trial.ROOT/'results.jsonl').read_text().splitlines()))
    require(len(rows)==len(jobs)==trial.PLAN['calls'],'count')
    prior=[]
    for r,(t,i,q) in zip(rows,jobs):
        require((t,i)==(r['turn'],r['case']),'order')
        require(all(0<r[k]<=30000 for k in ('ms','ack','connect')),'time')
        require(all(r[k] is None or 0<=r[k]<=r['ms'] for k in ('raw','first','sentence')),'latency')
        require(r['usable']==int(bool(r['completed'] and r['chars']))==int(bool(r['group'])),'status')
        require(len(r['pairs'])==(len(prior) if r['usable'] else 0),'history')
        if not r['usable']:
            continue
        exact=[]
        for n,(p,(j,run,end,start)) in enumerate(zip(prior,r['pairs']),1):
            require(0<=j<=1000 and 0<=end<=run<=min(p['chars'],r['chars']) and 0<=start<=run,'scores')
            if run==p['chars']==r['chars']:
                require(start==end==run and j==1000,'exact')
                exact.append(n)
        require(r['group']==(exact or [len(prior)+1])[0],'group')
        prior.append(r)
    return rows


def summarize(pairs):
    hits=[(a,b,s) for a,b,s in pairs if flag(s[:3])]
    degrees=Counter(n for a,b,_ in hits for n in (a,b))
    return dict(n=len(pairs),flagged=len(hits),affected=len(degrees),
                max_neighbours=max(degrees.values(),default=0),
                high=sum(s[0]>=750 for _,_,s in pairs),
                prefix=sum(s[3]>=8 for _,_,s in pairs),
                suffix=sum(s[2]>=8 for _,_,s in pairs),
                prefix_only=sum(j<500 and run==start and end<8 for _,_,(j,run,end,start) in hits),
                hits=hits)


def report():
    rows=read()
    groups=defaultdict(list)
    prior=[]
    ids=defaultdict(list)
    exact=[]
    for n,r in enumerate(rows,1):
        if not r['usable']:
            continue
        arm=r['case']%2
        key=f"{r['turn']}/{arm}"
        for (m,p),scores in zip(prior,r['pairs']):
            if r['group']==p['group']:
                exact.append([m,n])
            if arm!=p['case']%2:
                bucket='cross'
            elif r['turn']==p['turn']:
                bucket=key
            elif arm==0:
                bucket='fixed_between'
            else:
                bucket='same_variant' if r['case']==p['case'] else 'other_variant'
            groups[bucket].append((m,n,scores))
            if arm==p['case']%2:
                groups[f'pooled/{arm}'].append((m,n,scores))
        ids[key].append(n)
        prior.append((n,r))
    out=dict(timing=timing(rows),human='pending',usable=len(prior),exact=exact,
             distinct=len({r['group'] for _,r in prior}))
    for name,pairs in groups.items():
        out[name]=summarize(pairs)
    for key,order in ids.items():
        hits=out[key]['hits']
        out[key]['recent']=[n for a,n in enumerate(order) if any(
            i in order[max(0,a-3):a] and j==n for i,j,_ in hits)]
        out[key]['timing']=timing([rows[n-1] for n in order])
        out[key]['distinct']=len({rows[n-1]['group'] for n in order})
    # Post-hoc: show exact repeats by collection position, not just pair totals.
    exact_groups=defaultdict(list)
    for n,r in prior:
        exact_groups[r['group']].append(n)
    out['exact_groups']=[v for v in exact_groups.values() if len(v)>1]
    for arm in (0,1):
        out[f'pooled/{arm}']['distinct']=len({r['group'] for n,r in prior if r['case']%2==arm})
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
