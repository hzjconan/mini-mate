"""Offline factorial replay. Map globally blinded punchline labels back to collection order."""
from collections import Counter
import json
import sampling_cross_input as trial
from freshness_sb_report import read,summary
from replay import require,checked
from freshness_report import flag

FROZEN='084938d91dde895d12be27754f389095cca22edc66a10e1c06638770500819e5'
ARCHIVE='37f25b089263942b2ac63324e73e95fce21365f3674826d08bd4b3230dd9eec0'
RATINGS='6d152e26df5831a6d9bfcf7af450f32a0e8342891119a317b0de881552a1140b'


def human(scores,observed=None):
    slots=trial.blind()
    require(len(scores)==len(slots)==len(set(slots))==240,'sample')
    groups=[]
    ratings={}
    for i,(slot,row) in enumerate(zip(slots,scores)):
        complete,logic,fun,persona,match=row
        require(all(type(v)==int for v in row) and all(v in (1,2) for v in (complete,logic,persona))
                and fun in (1,2,3) and 0<=match<=i,'rating')
        groups.append(groups[match-1] if match else i+1)
        ratings[slot]=(groups[-1],row[:4])
    out={}
    for arm in trial.ARMS:
        rows=[ratings[t,i,k] for t,i,k,q in trial.jobs() if k==arm]
        good=[g for g,r in rows if r==[2,2,3,2]]
        all_groups=[g for g,r in rows]
        chunks=[rows[i:i+10] for i in range(0,40,10)]
        tens=[len({g for g,r in part if r==[2,2,3,2]}) for part in chunks]
        distinct=[len({g for g,r in part if r[0]==2}) for part in chunks]
        turns=[all_groups[:20],all_groups[20:]]
        out[arm]=dict(complete=sum(r[0]==2 for g,r in rows),logical=sum(r[1]==2 for g,r in rows),
                      fun=[sum(r[2]==n for g,r in rows) for n in (1,2,3)],
                      persona=sum(r[3]==2 for g,r in rows),qualifying=len(set(good)),
                      distinct=len({g for g,r in rows if r[0]==2}),max_family=max(Counter(all_groups).values()),
                      tens=tens,distinct_tens=distinct,mean_ten=sum(tens)/4,
                      hits=sum(d>=8 and n>=7 for d,n in zip(distinct,tens)),
                      adjacent=sum(x==y for ids in turns for x,y in zip(ids,ids[1:])),
                      windows=sum(len(set(ids[j:j+3]))<3 for ids in turns for j in range(18)))
        # Secondary checks: match raw score groups against lexical indicators, across both rounds.
        if observed is not None:
            samples=[row for row in observed if row['arm']==arm]
            cross=[0]*4
            for i,row in enumerate(samples):
                for j,score in enumerate(row['pairs']):
                    cross[2*int(all_groups[i]==all_groups[j])+int(flag(score[:3]))]+=1
            out[arm]['lexical_check']=cross
            out[arm]['group_counts']=dict(Counter(all_groups))
    out['global_groups']=len(set(groups))
    out['k_effect']=[out[y]['mean_ten']-out[x]['mean_ten'] for x,y in ('AB','CD','EF')]
    return out


def report():
    rows=read(trial,FROZEN,ARCHIVE)
    for r in rows:
        temp,limit=trial.ARMS[r['arm']]
        require(r['echo']==limit and abs(r['temperature']-temp)<1e-5,'parameter')
        require(set(r['tags'])==set(trial.base.tags('')) and
                all(x in (0,1) for x in r['tags'].values()),'tags')
    out=dict(human='pending',confirmed=len(rows),reconnects=sum(x['reconnect'] for x in rows),
             top_p_echoed=sum(x['top_p'] is not None for x in rows))
    if RATINGS:
        out['human']=human(json.loads(checked((trial.ROOT/'ratings.json').read_bytes(),RATINGS)),rows)
    for k in trial.ARMS:
        arm=[x for x in rows if x['arm']==k]
        require(len(arm)==40,'arm count')
        for t in (None,1,2):
            part=[x for x in arm if t is None or x['turn']==t]
            d=summary(arm,t)
            d['tags']=dict(Counter(name for x in part for name,v in x['tags'].items() if v))
            d['issues']=sum(any(v for name,v in x['tags'].items() if name!='sentence_gap') for x in part)
            d['output']=sum(x['tokens']-x['prompt'] for x in part)
            out[f'{t}/{k}' if t else k]=d
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
