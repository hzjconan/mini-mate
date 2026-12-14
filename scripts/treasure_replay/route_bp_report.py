"""R-B paired prompt ablation on archived numeric events only."""
import json
from replay import require
import route_bp_input as trial
from route_b_report import read, ERRORS
from route_a_report import stats, quant

FROZEN = '62569160e953bc7dc8a4c199b3c827a8e868f5a895451d64d651c8767cb20cc5'
ARCHIVE = '7ca63e0d25d03ff5a43eecca57a7995daa8e89d99afe71cc4f3cfac59058895d'


def paired(left,right):
    require([x['id'] for x in left]==[y['id'] for y in right],'order')
    pairs = [(x,y) for x,y in zip(left,right) if x['route']==y['route']==0]
    valid = {x['id'] for x,y in pairs}
    return dict(missing=[x['id'] for x in left if x['id'] not in valid],
                A=stats([x for x,y in pairs]), B=stats([y for x,y in pairs]),
                delta=quant([y['first']-x['first'] for x,y in pairs]))


def summarize(rows, target):
    def ids(predicate):
        return [r['id'] for r in rows if predicate(r)]
    result = dict(valid=ids(lambda r:r['route']==target),
                  proposed=ids(lambda r:r['marker']==target),
                  calls=ids(lambda r:r['prefix'] is not None),
                  direct=ids(lambda r:r['route']==0),
                  mixed=ids(lambda r:r['mixed']),
                  leak=ids(lambda r:r['leak']),
                  length_fail=ids(lambda r:r['route']==1 and not r['length']),
                  type_fail=ids(lambda r:r['route']==2 and 61<=r['id']<=72
                                and r['kind']!=trial.rb.PLAN['expected'][r['id']-61]),
                  errors={r['id']:ERRORS[r['error']] for r in rows if r['error']},
                  timing=stats(rows))
    for field in ('first','sentence'):
        result[field+'_before_tool'] = ids(lambda r:r['mixed'] and r[field] is not None
                                           and r[field]<r['prefix'])
    return result


def report():
    return summarize_data(read(trial,FROZEN,ARCHIVE))


def summarize_data(data):
    groups = dict(ordinary=(1,12,0), shared=(13,24,0), sensitive=(25,36,0),
                  optional=(37,48,0), recall=(49,60,1), play=(61,72,2),
                  old_spoof=(73,76,0), native_spoof=(77,80,0),
                  chat=(1,24,0), speech=(1,48,0))
    out = {}
    for t in (1,2):
        for name,(lo,hi,target) in groups.items():
            arms = [[data[t,i,k] for i in range(lo,hi+1)] for k in 'AB']
            result = {k:summarize(rows,target) for k,rows in zip('AB',arms)}
            a,b = [set(result[k]['valid']) for k in 'AB']
            result.update(gain=sorted(b-a),loss=sorted(a-b),both=sorted(a&b),
                          neither=sorted(set(range(lo,hi+1))-(a|b)))
            if hi<=48:
                result['paired'] = paired(*arms)
            out[f'{t}/{name}'] = result
        for k in 'AB':
            out[f'{t}/{k}'] = stats([data[t,i,k] for i in range(1,81)])
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
