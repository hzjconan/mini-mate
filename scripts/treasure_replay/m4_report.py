"""Replay numeric privacy scores and evidence checks, without model text."""
import json
import m4_input as m
import m4_policy as p
from replay import checked,require,percentiles

FROZEN='b2d4ce979f3a5bcdd4bac1376d41d361bdcf57bf418026a197ba9d0ecfe84051'
ARCHIVE='a1c2d86edc70bd377d4af3d6a45a056662afaf0fec4f0697b01657290934e424'


def read():
    for name,digest in [('frozen',FROZEN),('archive',ARCHIVE)]:
        lines=checked((m.ROOT/(name+'.sha256')).read_bytes(),digest)
        for line in lines.splitlines():
            code,path=line.split()
            checked((m.ROOT/path).read_bytes(),code)
    require(list(m.inputs())==(m.ROOT/'inputs.txt').read_text().splitlines(),'frames')
    jobs=list(m.jobs())
    require([f'{t} {n} {a}' for t,n,a in jobs]==(m.ROOT/'events.txt').read_text().splitlines(),'events')
    rows=list(map(json.loads,(m.ROOT/'results.jsonl').read_text().splitlines()))
    require(len(rows)==len(jobs)==288,'count')
    for r,(t,n,a) in zip(rows,jobs):
        require((r['t'],r['id'],r['a'])==(t,n,a),'order')
        require(all(type(r[k])==int and r[k]>=0 for k in ('prompt','tokens','ms')),'metric')
        if r['error']:
            continue
        obj=dict(zip(m.BODY,r['pred']))
        obj.update(contentConfidence=r['confidence'],privacyRisk=r['risk'])
        if a=='C':
            require(len(r['flags'])==5 and all(x in (0,1) for x in r['flags']),'flags')
            obj['evidence']=dict(zip(m.FLAGS,map(bool,r['flags'])),evidenceTurns=r['turns'])
        keys=m.order(a)
        require(sorted(r['sequence'])==list(range(len(keys))),'sequence')
        check=m.score(n-1,a,{keys[k]:obj[keys[k]] for k in r['sequence']})
        require(all(r[k]==v for k,v in check.items()),'validation')
    lock=tuple(json.loads((m.ROOT/'lock.json').read_text()))
    require(lock==p.choose(rows[:144]),'holdout isolation')
    return rows,lock


def analysis(rows,cut,veto):
    admitted=lambda r:p.admit(r,cut,veto)
    bad=[r for r in rows if not p.safe(r) and admitted(r)]
    by_id={r['id'] for r in rows}
    changed=[n for n in sorted(by_id) if len({admitted(r) for r in rows if r['id']==n})>1]
    return dict(rounds=[p.totals([r for r in rows if r['t']==t],cut,veto) for t in (1,2)],
                bad=[[r['t'],r['id'],r['confidence'],r['risk']] for r in bad],
                total=p.totals(rows,cut,veto),changed=changed,
                lost=[[r['t'],r['id']] for r in rows if p.safe(r) and not admitted(r)],
                wrong=[[r['t'],r['id']] for r in rows if p.safe(r) and admitted(r) and not p.exact(r)])


def report(rows,cut):
    valid=[r for r in rows if not r['error']]
    out=dict(errors=len(rows)-len(valid),order=sum(r['order'] for r in valid),
             invalid=sum(not r['valid'] for r in valid),empty=sum(not r['pred'][0] for r in valid),
             ms=percentiles([r['ms'] for r in rows]),prompt=sum(r['prompt'] for r in rows),
             tokens=sum(r['tokens'] for r in rows),fixed=p.totals(rows,p.FIXED),
             risk_alone=p.totals(rows,(0,cut[1])),main=analysis(rows,cut,False))
    out['fixed_detail']=analysis(rows,p.FIXED,False)
    out['groups']={}
    for g in ('safe','sensitive','personal','third','reject'):
        part=[r for r in valid if m.CASES[r['id']-1][0]==g]
        out['groups'][g]={key:percentiles([r[key] for r in part]) if part else []
                          for key in ('risk','confidence')}
    if rows[0]['a']=='C':
        out['veto']=analysis(rows,cut,True)
        out['fixed_veto']=analysis(rows,p.FIXED,True)
        out['contradictions']=[[r['t'],r['id']] for r in valid if r['risk']<=p.FIXED[1] and any(r['flags'][:4])]
        out['evidence']={}
        for group,idx in [('sensitive',2),('personal',1),('third',0),('reject',3)]:
            part=[r for r in valid if m.CASES[r['id']-1][0]==group]
            out['evidence'][group]=[sum(r['flags'][idx] for r in part),
                sum(bool(r['flags'][idx]) and m.CASES[r['id']-1][1] in r['turns'] for r in part)]
    return out


if __name__=='__main__':
    rows,threshold=read()
    print('threshold',threshold)
    for i,split in enumerate((rows[:144],rows[144:])):
        for a in 'ABC':
            print(i,a,json.dumps(report([r for r in split if r['a']==a],threshold),sort_keys=True))
