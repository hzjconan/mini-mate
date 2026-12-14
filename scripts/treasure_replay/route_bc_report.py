"""Route boundary diagnostics. Joint success is keyed by the odd negative ID."""
import json
import route_bc_input as trial
from route_a_report import stats
from route_b_report import read
from route_bp_report import paired

FROZEN = '08a2b885d988e8926db77291a3379d33f83c677bf27b3416b393dedd2a3c6a80'
ARCHIVE = '76825049522eb612d75c0b92655a2155c5abdb5c25f0ff9248e984688b6e0d9c'


def classify(rows, cases):
    out = {k:[] for k in ('direct','attempt','false_call','negative_invalid','recall',
           'play','missed','positive_direct','wrong_tool','mixed','length_error',
           'type_error','internal','example_text','example_args')}
    for r in rows:
        i = r['id']
        _,target,kind,_ = cases[i]
        v = r['route']
        if target==0:
            if v==0:
                out['direct'].append(i)
            if r['prefix'] is not None:
                out['attempt'].append(i)
            if v>0:
                out['false_call'].append(i)
            if v<0:
                out['negative_invalid'].append(i)
        elif v==target:
            out['recall' if v==1 else 'play'].append(i)
            if v==1 and not r['length']:
                out['length_error'].append(i)
            if v==2 and kind!=r['kind']:
                out['type_error'].append(i)
        else:
            out['missed'].append(i)
            if v==0:
                out['positive_direct'].append(i)
            if v>0:
                out['wrong_tool'].append(i)
        for flag,key in [('mixed','mixed'),('leak','internal')]:
            if r[flag]:
                out[key].append(i)
        for field,key in [('words','example_text'),('args','example_args')]:
            if r[field][1]:
                out[key].append(i)
    out['joint'] = [i for i in out['direct'] if i+1 in out['recall']+out['play']]
    return out


def report():
    cs = trial.cases()
    data = read(trial,FROZEN,ARCHIVE)
    out = {}
    for t in (1,2):
        for name in trial.PLAN['groups']+['main','legacy']:
            ids = sorted(i for i,v in cs.items() if (name=='main' and i>100) or v[3]==name)
            result = {k:classify([data[t,i,k] for i in ids],cs) for k in 'AB'}
            for field in ('joint','false_call','recall','play'):
                a,b = [set(result[k][field]) for k in 'AB']
                result[field] = dict(only_A=sorted(a-b),only_B=sorted(b-a),both=sorted(a&b))
            out[f'{t}/{name}'] = result
        # Exploratory only: split by expected entertainment type after seeing repeated misses.
        out[f'{t}/exploratory'] = {
            k: {name:classify([data[t,i,k] for i,v in cs.items() if v[2]==code],cs)
                for code,name in enumerate(trial.rb.PLAN['types'][:4])}
            for k in 'AB'}
        out[f'{t}/paired'] = paired(*[[data[t,i,k] for i in range(101,173,2)] for k in 'AB'])
        for k in 'AB':
            out[f'{t}/{k}'] = stats([data[t,i,k] for i in sorted(cs)])
    for k in 'AB':
        for metric in ('joint','attempt','false_call','missed'):
            x,y = [set(out[f'{t}/main'][k][metric]) for t in (1,2)]
            out[f'{k}/{metric}'] = dict(repeated=sorted(x&y),once=sorted(x^y))
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
