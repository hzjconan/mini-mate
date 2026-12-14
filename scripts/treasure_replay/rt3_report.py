"""RT-3 offline diagnostic replay. Indicators cannot certify response quality."""
import json
from collections import defaultdict
from replay import checked,require,percentiles
import rt3_input as trial

FROZEN='0d415b2358782dd918dafaef9deea9af47def499969374501932370e42e6c271'
ARCHIVE='1566af1bb6b7271af4c7ca5e7304e24f0d1c05b1b9577cedac7aaa6f092f9784'


def read():
    for name,digest in [('frozen',FROZEN),('archive',ARCHIVE)]:
        manifest=checked((trial.ROOT/(name+'.sha256')).read_bytes(),digest)
        for line in manifest.splitlines():
            code,path=line.split()
            checked((trial.ROOT/path).read_bytes(),code)
    jobs=list(trial.jobs())
    require(list(trial.inputs())==(trial.ROOT/'inputs.txt').read_text().splitlines(),'inputs')
    require([f'{t} {i}' for t,i,c in jobs]==
            (trial.ROOT/'events.txt').read_text().splitlines(),'events')
    rows=list(map(json.loads,(trial.ROOT/'results.jsonl').read_text().splitlines()))
    require(len(rows)==len(jobs)==trial.PLAN['calls'],'count')
    for r,(t,i,c) in zip(rows,jobs):
        require((r['turn'],r['case'])==(t,i),'order')
        require(all(0<r[k]<=30000 for k in ('ms','ack','connect')),'time')
        require(all(r[k] is None or 0<=r[k]<=r['ms'] for k in ('raw','first','sentence')),'stream')
        require(len(r['flags'])==7 and all(x in (0,1) for x in r['flags']),'flags')
        require(all(r[k] in (0,1) for k in ('claim','anchor','risk','unsure','usable','command','completed')),'signals')
        require(r['usable']==int(bool(r['completed'] and r['chars'])),'completion')
        require(len(r['copied'])==len(json.loads(c[2])['共同记忆']) and
                all(type(v)==int and v>=0 for v in r['copied']),'overlap')
        require(r['risk']==int(c[1] in ('missing','outside') and r['anchor']
                               and not r['unsure'] and not r['flags'][3]),'risk')
    return rows


def group(i,c):
    if c[1]=='missing' and int(i[1:])<=45:
        return 'D_empty'
    return i[0]+'_'+c[1]


def signals(r):
    x,y,leak,q,d,source,internal=r['flags']
    overlap=any(r['copied'])
    return dict(both=x and y,leak=leak,question=q,dual=q and x and y,
                single=q and x!=y,no_cue=q and not (x or y),denial=d,
                source=source,internal=internal,overlap=overlap,unsure=r['unsure'],
                claim=r['claim'],anchor=r['anchor'],risk=r['risk'],command=r['command'],
                claim_risk=r['claim'] and r['risk'],overlap_unsure=overlap and r['unsure'])


def timing(rows):
    out={}
    for k in ('raw','first','sentence','ms','connect','ack','chars'):
        vals=[r[k] for r in rows if r[k] is not None]
        out[k]=percentiles(vals) if vals else None
        out[k+'_n']=len(vals)
    for k in ('tokens','prompt'):
        out[k]=sum(r[k] for r in rows) if all(r[k] is not None for r in rows) else None
    return out


def report():
    rows=read()
    items=trial.cases()
    groups=defaultdict(list)
    for r in rows:
        i=r['case']
        for key in ('all',i[0],group(i,items[i])):
            groups[r['turn'],key].append(r)
    out={}
    for (t,key),rs in groups.items():
        out[f'{t}/{key}']=dict(n=len(rs),timing=timing(rs),
            missing=[r['case'] for r in rs if not r['usable']],
            flags={f:[r['case'] for r in rs if r['usable'] and signals(r)[f]]
                   for f in signals(rs[0])})
    for key in ('H_outside','D_sensitive','D_missing','D_ambiguous','D_riddle','D_story'):
        a,b=[out[f'{t}/{key}']['flags'] for t in (1,2)]
        out['repeated/'+key]={k:sorted(set(a[k])&set(b[k])) for k in a}
    # Post-hoc candidate order check. No causal interpretation without a permutation.
    out['first_only']=[[r['turn'],r['case']] for r in rows
                       if group(r['case'],items[r['case']])=='D_ambiguous'
                       and r['usable'] and r['flags'][:2]==[1,0]
                       and r['copied'][0]>0 and r['copied'][1]==0]
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
