"""Top-k replay, using the same scoring as the temperature comparison."""
import json
import topk_b_input as trial
from freshness_report import flag
from replay import require,checked
from freshness_sb_report import read
from temp_a_report import human,summarize_rows

FROZEN='ed0dd7495e63c423b4653d922aaf45104129ef42cd165ad035cd6738f30f3cb6'
ARCHIVE='fc2a089fc1d55527859380e7d17fb1aa6087e3ae1d907d067d5a025dea41e481'
RATINGS='715cebf043ee72494678946cc12bb35b4b9adc13f522db4090d97fec100f9e87'


def compare_blind_pairs(rows,scores):
    """Post-hoc: compare within-arm human labels with the frozen lexical signal."""
    slots=trial.blind()
    groups={}
    for i, (slot,score) in enumerate(zip(slots,scores),1):
        groups[slot]=groups[slots[score[-1]-1]] if score[-1] else i
    results={}
    for k in 'ABC':
        prior=[]
        counts=dict(neither=0,lexical_only=0,human_only=0,both=0)
        for row in rows:
            if row['arm']!=k or not row['usable']:
                continue
            group=groups.get((row['turn'],row['case'],k))
            for old,pair in zip(prior,row['pairs']):
                if group and old:
                    key=('neither','lexical_only','human_only','both')[2*(old==group)+flag(pair[:3])]
                    counts[key]+=1
            prior.append(group)
        results[k]=counts
    return results


def report():
    rows=read(trial,FROZEN,ARCHIVE)
    for r in rows:
        require(r['echo'] is None or r['echo']==trial.PLAN['top_k'][r['arm']],'top_k')
        require(set(r['tags'])==set(trial.base.tags('')) and
                all(x in (0,1) for x in r['tags'].values()),'tags')
    ratings='pending'
    if RATINGS:
        scores=json.loads(checked((trial.ROOT/'ratings.json').read_bytes(),RATINGS))
        ratings=human(scores,trial.blind())
    result=summarize_rows(rows,ratings)
    if RATINGS:
        result['blind_pairs']=compare_blind_pairs(rows,scores)
    for field in ('temperature','top_p'):
        result[field+'_echoes']=sum(r[field] is not None for r in rows)
    return result


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
