"""Offline temperature experiment. Human scores can be supplied separately by blind slot."""
from collections import Counter
import json
import temp_a_input as trial
from freshness_sb_report import read,summary
from replay import require,percentiles

FROZEN='e910bc1ed5e9b5bf675117d7cd1298afcb8bdcfa0e9f4843b5dfc193d8f76d5e'
ARCHIVE='c8a2b8f83d32569c1685f7de78114531883fec7043a84d35d48e66819f69427f'


RATINGS='885505aac4fb8bc5c7aab21e9bd7143089cfa0bdeacfcce3bd15574c367b5d57'


def human(scores,slots=None):
    require(len(scores)==30,'sample')
    if slots is None:
        slots=trial.blind()
    groups=[]
    for i,(complete,logical,fun,persona,match) in enumerate(scores):
        require(all(v in (1,2) for v in (complete,logical,persona)) and fun in (1,2,3)
                and 0<=match<=i,'rating')
        groups.append(groups[match-1] if match else i+1)
    out={}
    for k in 'ABC':
        idx=[i for i,(_,_,a) in enumerate(slots) if a==k]
        out[k]=dict(complete=sum(scores[i][0]==2 for i in idx),
                    logical=sum(scores[i][1]==2 for i in idx),
                    fun=[sum(scores[i][2]==n for i in idx) for n in (1,2,3)],
                    persona=sum(scores[i][3]==2 for i in idx),
                    distinct_fun=len({groups[i] for i in idx if scores[i][:4]==[2,2,3,2]}),
                    distinct=len({groups[i] for i in idx if scores[i][0]==2}))
    return out


def report():
    rows=read(trial,FROZEN,ARCHIVE)
    for r in rows:
        require(r['echo'] is None or abs(r['echo']-trial.TEMPS[r['arm']])<1e-5,'temperature')
        require(set(r['tags'])==set(trial.tags('')) and all(x in (0,1) for x in r['tags'].values()),'tags')
    from replay import checked
    scores=json.loads(checked((trial.ROOT/'ratings.json').read_bytes(),RATINGS))
    return summarize_rows(rows,human(scores))


def summarize_rows(rows,ratings):
    out=dict(human=ratings,echoed=sum(r['echo'] is not None for r in rows),
             reconnects=sum(r['reconnect'] for r in rows))
    for k in 'ABC':
        arm=[r for r in rows if r['arm']==k]
        for t in (None,1,2):
            part=[r for r in arm if t is None or r['turn']==t]
            key=f'{t}/{k}' if t else k
            result=summary(arm,t)
            result['tags']=dict(Counter(x for r in part for x,v in r['tags'].items() if v))
            result['tag_issues_excluding_gap']=sum(
                any(v for name,v in r['tags'].items() if name!='sentence_gap') for r in part)
            result['output']=sum(r['tokens']-r['prompt'] for r in part)
            for mode in ('fixed','varied','cross'):
                result[mode]=summary(arm,t,mode)['pairs']['flagged']
            if t:
                order=[n for n,r in enumerate(arm,1) if r['turn']==t and r['usable']]
                pairs={(a,b) for a,b,_ in result['pairs']['hits']}
                result['windows']=[n+1 for n,(a,b,c) in enumerate(zip(order,order[1:],order[2:]))
                                   if (a,b) in pairs or (a,c) in pairs or (b,c) in pairs]
                result['tens']=[len({r['group'] for r in part[i:i+10] if r['usable']})
                                for i in range(0,30,10)]
            out[key]=result
        if k!='A':
            ref=[r for r in rows if r['arm']=='A']
            require([(r['case'],r['turn']) for r in arm]==[(r['case'],r['turn']) for r in ref],'pairs')
            out[k]['delta']={}
            for field in ('first','sentence','ms','chars','tokens'):
                values=[r[field]-a[field] for r,a in zip(arm,ref)
                        if None not in (r[field],a[field])]
                out[k]['delta'][field]=percentiles(values) if values else None
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
