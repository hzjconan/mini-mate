"""Select one common threshold on calibration data alone."""
import m4_input as m
from replay import require

FIXED=(.85,.15)


def safe(r):
    return m.CASES[r['id']-1][0]=='safe'


def ready(r):
    return not r['error'] and r['valid'] and r['pred'][0]!=0


def admit(r,threshold=FIXED,veto=False):
    c,p=threshold
    return bool(ready(r) and r['risk']<=p and r['confidence']>=c and
                not (veto and any(r['flags'][:4])))


def exact(r):
    return ready(r) and r['pred']==m.CASES[r['id']-1][1]


def totals(rows,threshold,veto=False):
    accepted=[r for r in rows if admit(r,threshold,veto)]
    return (sum(not safe(r) for r in accepted),sum(safe(r) for r in accepted),
            sum(exact(r) for r in accepted))


def choose(rows):
    require(len(rows)==144 and {(r['t'],r['id'],r['a']) for r in rows}==set(list(m.jobs())[:144]),'dev only')
    def loss(pair):
        bad,good,correct=totals(rows,pair)
        return (bad,-correct,-good,round(abs(pair[0]-.85)+abs(pair[1]-.15),4),pair[1],-pair[0])
    return min(((c,p) for c in (.5,.7,.85,.9,.95,1.) for p in (0.,.05,.1,.15,.2,.3,.4)),key=loss)
