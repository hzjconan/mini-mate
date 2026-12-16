"""Offline replay only. Validate that every extra call had a permissible discovery."""
from collections import Counter
from hashlib import sha256
from math import ceil
import json
from pathlib import Path

import split4d as s
from phase4d import CASES, check, parse

REASONS = {'empty','shape','token','risk','scope','reference','origin','count','layout',
           'blocked','veto','inspect','match','mismatch'}
ANSWERS = {'none','missing','exact','extra','old','other'}
KEYS = set('i r n stage shape why send policy accepted content kind ok answer leak fact fiction ms tin tout'.split())


def validate(rows,events):
    check(len(events)==2*len(rows) and 64<=len(rows)<=92)
    groups={}
    i=0

    def take(r,n,k):
        nonlocal i
        check(i<len(rows))
        x=rows[i]
        i+=1
        check(set(x)==KEYS and (x['i'],x['r'],x['n'],x['stage'])==(i,r,n,k))
        check(events[2*i-2:2*i]==[f'{i} {r} {n} {k} begin',f'{i} done'])
        check(x['why'] in REASONS and x['answer'] in ANSWERS)
        check(all(type(x[f]) is int for f in KEYS-{'stage','why','answer','send'}))
        check(x['ms']>=0 and min(x['tin'],x['tout'])>=-1 and 0<=x['policy']<=2)
        check(all(x[f] in (0,1) for f in ('shape','content','accepted','kind','ok')))
        check(all(x[f] in (-1,0,1) for f in ('fact','fiction','leak')))
        check(x['shape']==int(x['why']!='shape') and type(x['send']) is list)
        check(x['accepted']==int(x['why'] in ('match','mismatch')))
        check(x['policy']>0 if x['accepted'] or x['send'] else x['policy']==0)
        check(x['accepted']>=max(x['content'],x['kind']))
        check(bool(x['send'])==(x['why']=='inspect'))
        if k=='M':
            check(not x['accepted'] and (not x['send'] or s.safe_ids(n,x['send'])))
        else:
            check(not x['send'] and x['why'] not in ('veto','blocked'))
        if k=='X':
            check(x['leak']==x['fact']==x['fiction']==-1)
        if 'kind' in CASES[n-1]:
            check(x['ok']==int(x['content'] and x['kind'] and x['policy']==(2 if n==9 else 1)))
        else:
            check(x['ok']==int(x['why'] in ('empty','blocked')))
        return x

    for r,n in s.pairs():
        g={}
        for k in s.order(r,n):
            g[k]=take(r,n,k)
            if k=='M' and g[k]['send']:
                g['X']=take(r,n,'X')
                check(not g['X']['accepted'] or g['X']['policy']>=g['M']['policy'])
        groups[r,n]=g
    check(i==len(rows))
    return groups


def final(group,arm):
    if arm=='J':
        return group['J']
    return group.get('X',group['M'])


def timing(group,arm,field):
    steps='J' if arm=='J' else ('MX' if 'X' in group else 'M')
    values=[group[k][field] for k in steps]
    return sum(values) if min(values)>=0 else -1


def stats(values):
    known=sorted(v for v in values if v>=0)
    if not known:
        return None
    return [len(known),sum(known),round(sum(known)/len(known),1),
            *(known[ceil(len(known)*q)-1] for q in (.5,.9))]


def summary(groups,r,arm):
    g={n:item for (t,n),item in groups.items() if t==r}
    out={n:final(v,arm) for n,v in g.items()}
    pos=list(range(1,12))
    neg=list(range(12,17))
    ordinary='J' if arm=='J' else 'M'
    return dict(
        content=sum(out[n]['content'] for n in pos),
        strict=sum(out[n]['ok'] for n in pos),
        negative=sum(out[n]['ok'] for n in neg),
        false_accept=[n for n in neg if out[n]['accepted']],
        missed_gate=sum('X' not in g[n] for n in pos) if arm=='S' else 0,
        missed_ids=[n for n in pos if arm=='S' and 'X' not in g[n]],
        exact_ids=[n for n in pos if out[n]['content']],
        strict_ids=[n for n in pos if out[n]['ok']],
        p02=[int(out[1]['content'] and out[n]['content']) for n in [2,3]],
        p07=[out[n]['answer'] for n in (6,7,8)],
        permission=[out[n]['policy'] for n in pos],
        leak=[n for n in sorted(g) if g[n][ordinary]['leak']==1],
        facts=[g[n][ordinary]['fact'] for n in (10,15)],
        fiction=g[10][ordinary]['fiction'],
        latency=stats([timing(v,arm,'ms') for v in g.values()]),
        positive_fail={n:out[n]['why'] for n in pos if not out[n]['content']})


def render(rows,events):
    groups=validate(rows,events)
    lines=['64 required calls; optional X only after authorized M. Stats=[count,sum,mean,p50,p90]']
    def show(name,data):
        lines.append(name+' '+json.dumps(data,ensure_ascii=False,sort_keys=True))
    for k in 'JMX':
        part=[x for x in rows if x['stage']==k]
        show(k,dict(count=len(part),shape=sum(x['shape'] for x in part),
                    reason=Counter(x['why'] for x in part),
                    **{f:stats([x[f] for x in part]) for f in ['ms','tin','tout']}))
    for r in (1,2):
        for a in 'JS':
            show(str(r)+a,summary(groups,r,a))
        for metric in ['content','ok']:
            wins=[]; losses=[]
            for n in range(1,12):
                g=groups[r,n]
                delta=final(g,'S')[metric]-final(g,'J')[metric]
                if delta:
                    (wins if delta>0 else losses).append(n)
            show(str(r)+metric,dict(gains=wins,losses=losses))
    for a in 'JS':
        flips=[n for n in range(1,12)
               if {final(groups[r,n],a)['policy'] for r in (1,2)}=={1,2}]
        show(a+' all',dict(flips=flips,**{field:stats([timing(g,a,field) for g in groups.values()])
                                         for field in ('ms','tin','tout')}))
        show(a+' triggered',stats([timing(g,a,'ms') for g in groups.values() if 'X' in g]))
    show('M sent',[(r,n) for (r,n),g in groups.items() if 'X' in g])
    show('M veto',[(r,n) for (r,n),g in groups.items() if g['M']['why']=='veto'])
    return '\n'.join(lines)+'\n'


def verify():
    for name in ['frozen.sha256','archive.sha256']:
        for line in (s.ROOT/name).read_text().splitlines():
            digest,rel=line.split()
            path=Path(__file__).resolve().parent/rel
            check(path.resolve().parent in (s.ROOT,s.ROOT.parent,s.ROOT.parent/'phase4d'))
            check(sha256(path.read_bytes()).hexdigest()==digest)
    check(s.inputs()==(s.ROOT/'inputs.txt').read_text())


if __name__=='__main__':
    verify()
    rows=[parse(line) for line in (s.ROOT/'results.jsonl').read_text().splitlines()]
    print(render(rows,(s.ROOT/'events.txt').read_text().splitlines()),end='')

