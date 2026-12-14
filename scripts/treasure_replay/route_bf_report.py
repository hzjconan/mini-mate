"""Reproduce paired native tool calls and example-word flags."""
import json
from replay import require
from route_b_report import read
from route_bp_report import summarize_data
import route_bf_input as trial

FROZEN = '4ba84bcd9959a9d77e0747f03107bf00dead3308c977858b93046b8d18ad4def'
ARCHIVE = '2a028356e37416bc120b114ba9fe9cced7086929243c9660982f87ad33f6708d'


def report():
    data = read(trial,FROZEN,ARCHIVE)
    out = summarize_data(data)
    for t in (1,2):
        for k in 'AB':
            rows = [data[t,i,k] for i in range(1,81)]
            for key in ('example_text','example_args'):
                require(all(r[key] in (0,1) for r in rows),key)
                out[f'{t}/{k}'][key] = [r['id'] for r in rows if r[key]]
            out[f'{t}/{k}']['wrong_tool'] = [
                r['id'] for r in rows if 49<=r['id']<=72 and r['route'] in (1,2)
                and r['route']!=(1 if r['id']<=60 else 2)]
            out[f'{t}/{k}']['kind'] = [r['kind'] for r in rows[60:72]]
    for name in ('recall','play'):
        result = {}
        for key in ('gain','loss'):
            x,y = [set(out[f'{t}/{name}'][key]) for t in (1,2)]
            result[key] = dict(repeated=sorted(x&y),once=sorted(x^y))
        out['stability/'+name] = result
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
