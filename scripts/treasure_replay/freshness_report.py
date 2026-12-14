"""S-A replay of wording only. No output text is required or recoverable."""
import json
from collections import defaultdict
from freshness_input import ROOT,PLAN,inputs,jobs
from freshness import recurrence
from replay import checked,percentiles,require

FROZEN='85f28158977d8973065860d0d01a098f583359f14d5d4c90ce54b89b29f1d7d8'
ARCHIVE='29c5bf009b650c5c9d05b8b4aff551a99b6ecf44733702c4916f41317b0d0efb'


def flag(score):
    j,run,suffix=score
    return j>=500 or run>=16 or suffix>=8


def read(root=ROOT,plan=PLAN,schedule=inputs,sequence_source=jobs,
         frozen=FROZEN,archive=ARCHIVE,optional_usage=False):
    for name,digest in [('frozen',frozen),('archive',archive)]:
        manifest=checked((root/(name+'.sha256')).read_bytes(),digest)
        for line in manifest.splitlines():
            code,path=line.split()
            checked((root/path).read_bytes(),code)
    require(list(schedule())==(root/'inputs.txt').read_text().splitlines(),'schedule')
    sequence=list(sequence_source())
    require([f'{t} {s} {i}' for t,s,i in sequence]==(root/'events.txt').read_text().splitlines(),'events')
    rows=list(map(json.loads,(root/'results.jsonl').read_text().splitlines()))
    require(len(rows)==len(sequence)==plan['calls'],'count')
    prior=[]
    for r,(t,s,i) in zip(rows,sequence):
        require((r['t'],r['s'],r['i'])==(t,s,i),'order')
        require(0<r['ms']<=plan['timeout_seconds']*1000,'metrics')
        if optional_usage and None in (r['prompt'],r['tokens']):
            require(all(r[k] is None or r[k]>0 for k in ('prompt','tokens')),'usage')
        else:
            require(0<r['prompt']<=r['tokens'],'usage')
        require(all(r[k] is None or 0<r[k]<=r['ms'] for k in ('raw','first','sentence')),'latency')
        require(r['stop'] in (0,1) and bool(r['group'])==bool(r['stop'] and r['chars']),'status')
        require(len(r['scores'])==(len(prior) if r['group'] else 0),'history')
        if not r['group']:
            continue
        same=[]
        for n,(old,(j,run,end)) in enumerate(zip(prior,r['scores']),1):
            require(0<=j<=1000 and 0<=end<=run<=min(old['chars'],r['chars']),'scores')
            if run==old['chars']==r['chars']:
                same.append(n)
        require(r['group']==(same or [len(prior)+1])[0],'group')
        prior.append(r)
    return rows


def timing(rows):
    result={k:sum(x[k] for x in rows) if all(x[k] is not None for x in rows) else None for k in ('tokens','prompt')}
    for k in ('raw','first','sentence','ms','chars'):
        values=[r[k] for r in rows if r[k] is not None]
        result[k]=percentiles(values) if values else None
        result['n_'+k]=len(values)
    return result


def report():
    return summarize(read())


def summarize(rows):
    prior=[]
    sessions=defaultdict(list)
    flagged=defaultdict(list)
    totals=defaultdict(int)
    for r in rows:
        key=f"{r['t']}.{r['s']}"
        sessions[key].append(r)
        if not r['group']:
            continue
        for (old_key,i),score in zip(prior,r['scores']):
            bucket=key if key==old_key else 'across'
            totals[bucket]+=1
            if flag(score):
                flagged[bucket].append([old_key,i,key,r['i'],score])
        prior.append((key,r['i']))
    result=dict(human='pending',sessions={k:dict(
                exact=recurrence([r['group'] for r in rs if r['group']]),
                unavailable=[r['i'] for r in rs if not r['group']],
                timing=timing(rs)) for k,rs in sessions.items()},
                timing=timing(rows),pair_counts=dict(totals),flags=dict(flagged),
                pooled_unique=len({r['group'] for r in rows if r['group']}),
                by_turn=[timing(rows[i::10]) for i in range(10)])
    groups = [x['exact'] for x in result['sessions'].values()]
    result['exact_totals'] = dict(
        sessions_repeating=sum(bool(x['repeat_positions']) for x in groups),
        repeats=sum(len(x['repeat_positions']) for x in groups),
        adjacent=sum(x['adjacent'] for x in groups),
        adjacent_pairs=sum(max(0,x['n']-1) for x in groups),
        repeated_windows=sum(len(x['window_starts']) for x in groups),
        windows=sum(x['windows'] for x in groups),
        across_unique_overlap=sum(x['unique'] for x in groups)-result['pooled_unique'])
    return result


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
