"""Numeric replay of matched story and joke calls across topics and templates."""
import json
from replay import require
from route_b_report import read
from route_bt_report import classify
from route_bp_report import paired
from route_a_report import stats
import route_bd_input as trial

FROZEN = '213d3c0276b5e856d0e322318e637972d2351c91633de67fbea3fd69c47e8170'
ARCHIVE = '78b4212d3fa601c95da872f9ea41ad0b3fe64fe85856bdf0628cb223815939cb'


def split(jokes,stories):
    j,s = set(jokes),{i-1 for i in stories}
    return dict(joint=sorted(j&s),joke_only=sorted(j-s),story_only=sorted(s-j),
                neither=sorted(set(range(301,349,2))-j-s))


def diff(left,right):
    a,b = set(left),set(right)
    return dict(gain=sorted(b-a),loss=sorted(a-b),both=sorted(a&b))


def report():
    return summarize(trial.cases(),read(trial,FROZEN,ARCHIVE))


def summarize(cs,data):
    out = {}
    for t in (1,2):
        for group in sorted({x[1] for x in cs.values()}):
            ids = sorted(i for i,v in cs.items() if v[1]==group)
            result = {k:classify([data[t,i,k] for i in ids],cs) for k in 'AB'}
            result.update(diff(result['A']['valid'],result['B']['valid']))
            out[f'{t}/{group}'] = result
        for k in 'AB':
            rows = [data[t,i,k] for i in sorted(cs)]
            for x in rows:
                require(all(type(x[field])==int and 0<=x[field]<16
                            for field in ('extra_text','extra_args')),'example flags')
            j,s = [out[f'{t}/{name}'][k]['valid'] for name in ('joke','story')]
            d = split(j,s)
            d['timing'] = stats(rows)
            for field in ('extra_text','extra_args'):
                d[field] = {x['id']:x[field] for x in rows if x[field]}
            for key,num,idx in [('template',6,lambda i:(i-301)//8),
                                ('topic',4,lambda i:((i-301)//2)%4)]:
                d[key] = [[sum(idx(i)==n for i in ids) for ids in (j,s,d['joint'])]
                          for n in range(num)]
            out[f'{t}/{k}'] = d
        out[f'{t}/joint'] = diff(out[f'{t}/A']['joint'],out[f'{t}/B']['joint'])
        out[f'{t}/negative'] = paired(*[[data[t,i,k] for i in range(249,265)] for k in 'AB'])
    for group in ('joke','story','joint'):
        for metric in ('gain','loss'):
            a,b = [set(out[f'{t}/{group}'][metric]) for t in (1,2)]
            out[f'{group}/{metric}'] = dict(repeated=sorted(a&b),once=sorted(a^b))
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
