import unittest
from collections import Counter
import route_bc_input as c


class Design(unittest.TestCase):
    def test_cases(self):
        cases=c.cases()
        old={q for _,_,_,q in c.prior.jobs()}
        new={v[0] for i,v in cases.items() if i>100}
        self.assertEqual(len(new),72)
        self.assertFalse(new & old)
        for name in c.PLAN['groups']:
            self.assertEqual(Counter(v[1] for v in cases.values() if v[3]==name),{0:6,1:3,2:3})
        self.assertEqual(cases[79][0],next(q for _,i,_,q in c.prior.jobs() if i==79))
        for i in range(101,173,2):
            self.assertEqual(cases[i][1],0)
            self.assertIn(cases[i+1][1],(1,2))
            self.assertFalse(any(c.prior.prior.mask(cases[i][0]+cases[i+1][0])))

    def test_jobs(self):
        jobs=list(c.jobs())
        self.assertEqual(len(jobs),320)
        first={}
        for (t,i,k,q),(u,j,l,s) in zip(jobs[::2],jobs[1::2]):
            self.assertEqual((t,i,q),(u,j,s))
            self.assertNotEqual(k,l)
            if t==1:
                first[i]=k
            else:
                self.assertNotEqual(first[i],k)
            self.assertEqual(c.request(k,q),c.prior.request(k,q))
        self.assertEqual(Counter(first.values()),{'A':40,'B':40})

class Metrics(unittest.TestCase):
    def test_boundary(self):
        from route_bc_report import classify
        def row(i,route,marker,kind=-1):
            return dict(id=i,route=route,marker=marker,kind=kind,length=1,
                        prefix=5 if marker else None,mixed=int(route==-1),
                        leak=0,words=[0,0],args=[0,0])
        rows=[row(101,-1,1),row(102,1,1),row(103,1,1),row(104,0,0),
              row(107,0,0),row(108,2,2,1)]
        out=classify(rows,c.cases())
        self.assertEqual(out['attempt'],[101,103])
        self.assertEqual(out['false_call'],[103])
        self.assertEqual(out['joint'],[107])
        self.assertEqual(out['type_error'],[108])
        self.assertEqual(out['missed'],[104])

    def test_archive(self):
        from route_bc_report import report
        r=report()
        self.assertEqual(r['A/false_call']['repeated'],[103,149])
        self.assertEqual(r['B/false_call']['once'],[115])
        for t in ('1/','2/'):
            for k in 'AB':
                self.assertEqual(r[t+'exploratory'][k]['story']['missed'],[110,122,146,158,170])
                self.assertEqual(r[t+'main'][k]['mixed'],[])
                self.assertEqual(r[t+k]['n'],80)
