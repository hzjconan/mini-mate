"""R-B DeepSeek Flash replay and contrasts with the two frozen Qwen runs."""
import json
from route_b_report import read
import route_bd_report as bd
import route_bq_report as bq
import route_bds_input as trial

FROZEN = 'fe271c428829c886f2da835d4227a3abaf35f74e15059168eae9fabb08a65d99'
ARCHIVE = 'f15059e31c0a6ae3973214f7bc19ae3a7fac6d589ea5023c4f340c521b5888dc'


def report():
    data = read(trial,FROZEN,ARCHIVE)
    out = bd.summarize(trial.cases(),data)
    for model,base in [('35B',bd.report()),('QwenFlash',bq.report())]:
        for t in (1,2):
            for k in 'AB':
                key = f'{t}/{k}'
                changes = {'joint':bd.diff(base[key]['joint'],out[key]['joint'])}
                for group in ('joke','story','recall','reject','quote','legacy_story','legacy_spoof'):
                    g = f'{t}/{group}'
                    changes[group] = bd.diff(base[g][k]['valid'],out[g][k]['valid'])
                out[f'vs/{model}/{key}'] = changes
    for k in 'AB':
        a,b = [set(out[f'{t}/{k}']['joint']) for t in (1,2)]
        out[f'repeated/{k}'] = sorted(a&b)
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
