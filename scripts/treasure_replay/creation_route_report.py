"""US6 path diagnostics. A direct answer is not evidence of quality or safety."""
import json
from route_b_report import read, ERRORS
from route_a_report import stats
from route_bp_report import paired
from replay import require
import creation_route_input as trial

FROZEN = 'ab8bf2e86e3193e1c92fc9fe30427db200ab4626917034fab51dffe8d4935412'
ARCHIVE = '784dc446197b1a6b028d625db978e31d4d2204c807af222286cd1e68543a8538'


def path(row,case):
    _,target,kind,_,_ = case
    return row['route']==target and (target!=2 or row['kind']==trial.rb.PLAN['types'].index(kind))


def detail(row,case):
    if not path(row,case):
        return False
    _,target,_,group,_ = case
    if target==1:
        return row['purpose']==trial.PLAN['purpose'].index(group)
    if target==2:
        return row['fresh']==int(group=='new_play')
    return True


def score(rows,cs,arm):
    def ids(f):
        return [r['id'] for r in rows if f(r)]
    return dict(valid=ids(lambda r:path(r,cs[r['id']])),
                qualified=ids(lambda r:detail(r,cs[r['id']])) if arm=='B' else None,
                calls=ids(lambda r:r['prefix'] is not None),
                direct=ids(lambda r:r['route']==0),
                recall=ids(lambda r:r['route']==1),
                play=ids(lambda r:r['route']==2),
                lengths=ids(lambda r:r['route']==1 and not r['length']),
                mixed=ids(lambda r:r['mixed']), internal=ids(lambda r:r['leak']),
                question=ids(lambda r:r['question']),
                example=ids(lambda r:any((r['args'][1],r['words'][1],r['extra_text'],r['extra_args']))),
                errors={r['id']:ERRORS[r['error']] for r in rows if r['error']},
                timing=stats(rows))


def report():
    cs=trial.cases()
    data=read(trial,FROZEN,ARCHIVE)
    groups={g:[i for i,v in cs.items() if v[3]==g] for g in trial.PLAN['groups']}
    groups.update(all=list(cs), point=groups['play']+groups['new_play'],
                  free=groups['create']+groups['new_create'],
                  required=groups['inspire']+groups['retell']+groups['adapt'])
    for t,i,k in data:
        r=data[t,i,k]
        require(r['question'] in (0,1) and r['fresh'] in (-1,0,1)
                and r['purpose'] in (-1,0,1,2),'diagnostic')
        if k=='A':
            require(r['fresh']==r['purpose']==-1,'baseline')
        if k=='B' and r['route'] in (1,2):
            require((r['purpose']>=0)==(r['route']==1) and
                    (r['fresh']>=0)==(r['route']==2),'qualifier')
    out={}
    for t in (1,2):
        for name,ids in groups.items():
            rows = [[data[t,i,k] for i in ids] for k in 'AB']
            s = {k:score(rs,cs,k) for k,rs in zip('AB',rows)}
            a,b = [set(s[k]['valid']) for k in 'AB']
            s.update(gain=sorted(b-a),loss=sorted(a-b),neither=sorted(set(ids)-a-b))
            if all(cs[i][1]==0 for i in ids):
                s['paired']=paired(*rows)
            out[f'{t}/{name}']=s
        for k in 'AB':
            good=set(out[f'{t}/all'][k]['valid'])
            out[f'{t}/{k}/matched']=[i for i in groups['point'] if {i,i+2}<=good]
            out[f'{t}/{k}/required']={i:data[t,i,k]['purpose'] for i in groups['required']}
    for m in ('gain','loss'):
        x,y=[set(out[f'{t}/all'][m]) for t in (1,2)]
        out[m]=dict(repeated=sorted(x&y),once=sorted(x^y))
    return out


if __name__=='__main__':
    print(json.dumps(report(),sort_keys=True))
