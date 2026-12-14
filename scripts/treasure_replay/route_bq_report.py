"""Fixed native tool protocol, Flash vs historical 35B, with per-arm changes."""
import json
from route_b_report import read
import route_bd_report as baseline
import route_bq_input as trial

FROZEN = 'dc99ae75732715881f1308ca237df098f2b69455ca6065623c1d755e751d91dc'
ARCHIVE = '0bab8015f6a1166ec5585adecb582db315ba48e1698d46e634816149539b2745'


def report():
    result = baseline.summarize(trial.cases(),read(trial,FROZEN,ARCHIVE))
    old = baseline.report()
    for t in (1,2):
        for arm in 'AB':
            key = f'{t}/{arm}'
            compare = dict(joint=baseline.diff(old[key]['joint'],result[key]['joint']))
            for group in ('joke','story','recall','quote','reject','legacy_story','legacy_spoof'):
                g = f'{t}/{group}'
                compare[group] = baseline.diff(old[g][arm]['valid'],result[g][arm]['valid'])
            result['vs35/'+key] = compare
    for arm in 'AB':
        for group in ('joint','joke','story'):
            changes = [result[f'vs35/{t}/{arm}'][group] for t in (1,2)]
            result[f'repeated/{arm}/{group}'] = {
                k:sorted(set(changes[0][k]) & set(changes[1][k])) for k in ('gain','loss')}
    return result


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
