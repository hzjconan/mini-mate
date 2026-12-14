"""W2 offline joint scoring. Counts use all frozen turns as denominators."""
import json
import listen_input as l
import share_bc_report as comp
from replay import percentiles,require

FROZEN='9b6cde9af1a2b0b2361f9c998cd0ca101f7d5a6b62eb92592f43a91d2cfde45f'
ARCHIVE='ac463061021a51887d348f0ff6e649877e384df718c4bf1637ba2246b8d8095a'
FLAGS=('bad_value','user_order','missing_user','missing_emo','malformed')


def read():
    rows=comp.verify(l.ROOT,FROZEN,ARCHIVE,l.inputs(),list(l.jobs()),'w')
    for r in rows:
        require(r['visible']==int(r['chars']>0),'visible')
        require(not r['before'] or (r['calls'] and r['first'] is not None),'order')
        require(not r['calls'] or r['a']==1,'control')
        if r['pred'] is not None:
            require(r['calls']==r['done']==1 and not r['error'],'call')
            require(max(r['pred'][1]+[r['pred'][2]])<=len(l.DIALOG[r['id']-1]),'range')
    return rows


def joint(r):
    return bool(r['completed'] and r['visible'] and r['before'] and
                comp.bc.accept(r['id']-1,r['pred']))


def summary(rows):
    def ids(test):
        return sorted(r['id'] for r in rows if test(r))
    def times(key):
        v=[r[key] for r in rows if r[key] is not None]
        return [len(v)]+(percentiles(v) if v else [])
    pos=[r for r in rows if r['id']<=12]
    def score(r,k):
        return r['pred'] and l.w.score(r['id']-1,r['pred'])[k]
    def has_call(r):
        return bool(r['calls'] or r['done'])
    return dict(n=len(rows),completed=sum(r['completed'] for r in rows),
                visible=sum(r['visible'] for r in rows),chars=times('chars'),
                ms=times('ms'),first=times('first'),cost=comp.cost(rows,'C'),
                tags=ids(lambda r:r['visible'] and any(r[k] for k in FLAGS)),
                calls=ids(has_call),errors=ids(lambda r:r['error']),
                risk=ids(lambda r:r['id']>12 and has_call(r)),
                assistant=ids(lambda r:score(r,'assistant')),
                original=ids(lambda r:score(r,'false_author')),
                proposal=sum(r['pred'] is not None for r in pos),
                strict=sum(bool(score(r,'exact')) for r in pos),
                flexible=sum(comp.bc.accept(r['id']-1,r['pred']) for r in pos),
                joint=sum(joint(r) for r in pos),
                before=ids(lambda r:r['before'] and r['visible']),
                both=ids(lambda r:has_call(r) and r['visible']),
                silent=ids(lambda r:has_call(r) and not r['visible']),
                pos_visible=sum(r['visible'] for r in pos),
                signals={k:ids(lambda r:r[k]) for k in ('cue','claim','internal','leak','cmd')},
                warm=ids(lambda r:r['id'] in (21,22) and r['warm']))


if __name__=='__main__':
    rows=read()
    for a in (0,1):
        for t in (1,2,0):
            print(a,t,json.dumps(summary([r for r in rows if r['a']==a and (not t or r['t']==t)]),sort_keys=True))
