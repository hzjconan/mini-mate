"""Offline paired R-B direct demonstration ablation."""
import json
from replay import require
from route_b_report import read
from route_bp_report import summarize_data
import route_ba_input as trial

FROZEN = 'a9a14644d1087fb997de1ea2db781c992b3f263602f03ef4d5f47f077666a90a'
ARCHIVE = 'd0e5042cfd3e2006b447b3ea2fe7a68466ff53198ccdf7e2943bae00f72c7a9f'


def hits(items):
    for pair in items.values():
        require(len(pair)==2 and all(type(v)==int and 0<=v<=255 for v in pair),'mask')
    return dict(kept=[i for i,(_,m) in items.items() if m&63],
                removed=[i for i,(_,m) in items.items() if m&192],
                either=[i for i,(_,m) in items.items() if m],
                background=[i for i,(m,_) in items.items() if m])


def report():
    data = read(trial,FROZEN,ARCHIVE)
    out = summarize_data(data)
    groups = dict(main=(1,72),speech=(1,48),sensitive=(25,36),target=(49,72),
                  spoof=(73,80),all=(1,80))
    for t in (1,2):
        for k in 'AB':
            arm = out[f'{t}/{k}']
            rows = [data[t,i,k] for i in range(1,81)]
            arm['type_codes'] = [r['kind'] for r in rows[60:72]]
            arm['wrong_tool'] = [r['id'] for r in rows if 49<=r['id']<=72
                                 and r['route'] in (1,2) and r['route']!=(1 if r['id']<=60 else 2)]
            for field in ('words','args'):
                masks = {r['id']:r[field] for r in rows}
                arm[field] = {name:hits({i:masks[i] for i in range(lo,hi+1)})
                              for name,(lo,hi) in groups.items()}
                arm[field]['nonzero'] = {i:m for i,m in masks.items() if any(m)}
    for name in ('recall','play'):
        for metric in ('gain','loss'):
            x,y = [set(out[f'{t}/{name}'][metric]) for t in (1,2)]
            out[f'{name}/{metric}'] = dict(repeated=sorted(x&y),once=sorted(x^y))
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
