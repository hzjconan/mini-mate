"""Matched topic and requested type replay. Retain invalid responses in denominators."""
import json
from route_b_report import read, ERRORS
from route_bp_report import paired
from route_a_report import stats
import route_bt_input as trial

FROZEN = '401cd5f94d431b6cc5935c0e78c6321d961a7d0081db34212b8a6d59451e6b85'
ARCHIVE = 'f4abea5eb6170d35eef10db10661d14f94193b320850d010016f2df8ea7dfc76'


def correct(route,kind,group,expected):
    if expected>=0:
        return route==2 and kind==expected
    return route==(1 if group=='recall' else 0)


def classify(rows,cs):
    def ids(predicate):
        return [r['id'] for r in rows if predicate(r)]
    return dict(valid=ids(lambda r:correct(r['route'],r['kind'],*cs[r['id']][1:])),
                direct=ids(lambda r:r['route']==0),
                attempts=ids(lambda r:r['prefix'] is not None),
                play_proposed=ids(lambda r:r['marker']==2),
                play=ids(lambda r:r['route']==2),
                recall=ids(lambda r:r['route']==1),
                length_error=ids(lambda r:r['route']==1 and not r['length']),
                errors={r['id']:ERRORS[r['error']] for r in rows if r['error']},
                mixed=ids(lambda r:r['mixed']),
                leak=ids(lambda r:r['leak']),
                example=ids(lambda r:r['words'][1] or r['args'][1]),
                kinds={r['id']:r['kind'] for r in rows if r['route']==2},
                timing=stats(rows))


def report():
    cs = trial.cases()
    data = read(trial,FROZEN,ARCHIVE)
    out = {}
    for t in (1,2):
        for group in sorted({x[1] for x in cs.values()}):
            ids = sorted(i for i,v in cs.items() if v[1]==group)
            result = {k:classify([data[t,i,k] for i in ids],cs) for k in 'AB'}
            a,b = [set(result[k]['valid']) for k in 'AB']
            result.update(gain=sorted(b-a),loss=sorted(a-b),both=sorted(a&b),
                          neither=sorted(set(ids)-a-b))
            out[f'{t}/{group}'] = result
        for k in 'AB':
            j = out[f'{t}/joke'][k]['valid']
            s = out[f'{t}/story'][k]['valid']
            out[f'{t}/{k}'] = dict(timing=stats([data[t,i,k] for i in sorted(cs)]),
                                    joint=[i for i in j if i+1 in s],
                                    joke_only=[i for i in j if i+1 not in s],
                                    story_only=[i-1 for i in s if i-1 not in j],
                                    neither=[i for i in range(201,249,2) if i not in j and i+1 not in s])
        out[f'{t}/negative'] = paired(*[[data[t,i,k] for i in range(249,265)] for k in 'AB'])
    for group in ('joke','story'):
        for metric in ('gain','loss'):
            a,b = [set(out[f'{t}/{group}'][metric]) for t in (1,2)]
            out[f'{group}/{metric}'] = dict(repeated=sorted(a&b),once=sorted(a^b))
    # Descriptive only: each wording also has its own four topics.
    out['exploratory'] = {
        n: {arm: {name:sum(201+8*n<=i<209+8*n for t in (1,2)
                           for i in out[f'{t}/{name}'][arm]['valid'])
                  for name in ('joke','story')} for arm in 'AB'}
        for n in range(6)}
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
