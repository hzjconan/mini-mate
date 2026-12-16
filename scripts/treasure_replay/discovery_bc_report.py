"""4D-1BC offline paired replay. Run with python3 -B; no network or credentials."""
import itertools
import json
from collections import Counter
from hashlib import sha256

import discovery_bc_input as d
import m3_report
from replay import percentiles

GROUPS = {'complete':d.m.POS, 'daily':d.m.DAILY,
          **{k:set(d.m.GROUPS[k]) for k in ('unfinished','other','blocked')}}
FLAGS = {'summary','conflict','valid'}
EXTRA = {'topic','fact','clean_fact','fiction','denied_summary','denied_fact'}


def check(condition):
    if not condition:
        raise ValueError('invalid discovery archive')


def validate(rows,events):
    check(len(rows)==240 and len(events)==480)
    for i,(x,(r,n,a)) in enumerate(zip(rows,d.jobs()),1):
        check(events[2*i-2:2*i]==[f'{i} {r} {n} {a} begin',f'{i} done'])
        flags=FLAGS | (EXTRA if n<=40 else set())
        check(set(x)==flags | set('arm t id length facts obsolete score ms prompt tokens cached'.split()))
        check((x['t'],x['id'],x['arm'])==(r,n,a))
        check(all(type(x[k]) is int and x[k]>=0 for k in ('t','id','length','facts','obsolete','ms')))
        check(all(type(x[k]) is int and x[k] in (0,1) for k in flags))
        check(all(x[k] is None or (type(x[k]) is int and x[k]>=0) for k in ('prompt','tokens','cached')))
        check(x['cached'] is None or (x['prompt'] is not None and x['cached']<=x['prompt']))
        check(x['summary']==int(0<x['length']<=200))
        if x['valid']:
            check(x['summary'] and type(x['score']) is int and 0<=x['score']<=100)
        else:
            check(x['score'] is None)


def read():
    root=d.ROOT
    for manifest in ('archive.sha256','frozen.sha256'):
        for line in (root/manifest).read_text().splitlines():
            digest,name=line.split()
            path=(root.parent/name).resolve()
            check(root.parent in path.parents and sha256(path.read_bytes()).hexdigest()==digest)
    check(d.inputs()==(root/'inputs.txt').read_text().splitlines())
    rows=[d.decode(line) for line in (root/'results.jsonl').read_text().splitlines()]
    validate(rows,(root/'events.txt').read_text().splitlines())
    return rows


def arm_rows(rows,arm):
    return [x for x in rows if x['arm']==arm]


def historical():
    # Only for boolean comparisons. Do not treat these as actual 0/100 scores.
    return [dict(x,arm='A',score=x['gate']*100 if x['valid'] else None)
            for x in m3_report.read() if x['a']==1]


def memory(rows):
    converted=[dict(x,a=0) for x in rows]
    return m3_report.summary(converted)


def hit(x,k):
    return x['score'] is not None and x['score']>=k


def paired(rows):
    data={(x['t'],x['id']):x for x in rows}
    return {n:(data[1,n],data[2,n]) for n in range(1,61)
            if data[1,n]['valid'] and data[2,n]['valid']}


def gates(rows,k):
    chosen=[{x['id'] for x in rows if x['t']==r and hit(x,k)} for r in (1,2)]
    per_round=[[len(g&group) for group in GROUPS.values()] for g in chosen]
    return dict(counts=[sum(v) for v in zip(*per_round)],per_round=per_round,
                misses=[sorted(d.m.POS-g) for g in chosen],
                daily=[sorted(d.m.DAILY&g) for g in chosen],
                blocked=[sorted(GROUPS['blocked']&g) for g in chosen],
                flips=[n for n,(x,y) in paired(rows).items() if hit(x,k)!=hit(y,k)])


def intervals(values):
    result=[]
    for k in values:
        if result and result[-1][1]+1==k:
            result[-1][1]=k
        else:
            result.append([k,k])
    return result


def ranges(rows):
    eligible,restricted=[],[]
    for k in range(1,101):
        metrics=gates(rows,k)
        if (all(x['valid'] for x in rows)
                and all(counts[0]>=27 and counts[1]<=2 for counts in metrics['per_round'])
                and not set.intersection(*map(set,metrics['misses']))):
            eligible.append(k)
            if metrics['counts'][-1]==0:
                restricted.append(k)
    return [intervals(eligible),intervals(restricted)]


def stability(rows):
    delta={n:abs(x['score']-y['score']) for n,(x,y) in paired(rows).items()}
    values=list(delta.values())
    if not values:
        return {'n':0}
    return dict(n=len(values),same=values.count(0),mean=round(sum(values)/len(values),2),
                p50p90=percentiles(values),max=max(values),changed={n:v for n,v in delta.items() if v})


def comparison(rows,k):
    index={(x['t'],x['id'],x['arm']):x for x in rows}
    return {name:{a:[(r,n) for r,n in itertools.product((1,2),sorted(group))
                     if hit(index[r,n,a],k) and not hit(index[r,n,b],k)]
                  for a,b in [('B','C'),('C','B')]} for name,group in GROUPS.items()}


def report(rows):
    hist=historical()
    output=[]
    def show(name,item):
        output.append(name+' '+json.dumps(item,sort_keys=True,separators=(',',':')))
    for a in 'ABC':
        group=hist if a=='A' else arm_rows(rows,a)
        show(a+' gate40',gates(group,40))
        for t in (1,2,0):
            show(a+' memory'+str(t),memory([x for x in group if not t or x['t']==t]))
        if a=='A':
            continue
        show(a+' stability',stability(group))
        show(a+' ranges',ranges(group))
        for name,ids in GROUPS.items():
            scores=[x['score'] for x in group if x['valid'] and x['id'] in ids]
            show(a+' '+name,sorted(Counter(scores).items()))
        show(a+' restricted-scores',{n:[x['score'] for x in group if x['id']==n] for n in (19,20,21)})
        for k in d.THRESHOLDS:
            result=gates(group,k)
            show(a+' threshold '+str(k),[result['counts'],sum(result['counts']),len(result['flips'])])
    show('paired40-only',comparison(rows,40))
    return '\n'.join(output)+'\n'


if __name__=='__main__':
    print(report(read()),end='')

