import unittest
from collections import Counter
import route_bg_input as g
import route_ba_input as ba
import route_bc_input as bc
import route_bt_input as bt


class Design(unittest.TestCase):
    def test_fixed(self):
        jobs=list(g.jobs())
        self.assertEqual(len(jobs),320)
        self.assertEqual(len({(t,i) for t,i,k,q in jobs}),320)
        for t,i,k,q in jobs:
            self.assertEqual(k,'B')
            self.assertEqual(g.request(k,q),g.old.request('B',q))

    def test_fresh(self):
        cs=g.cases()
        past={q for m in (ba,bc,bt,g.old) for _,_,_,q in m.jobs()}
        self.assertEqual(len({v[0] for v in cs.values()}),160)
        for q,*_ in cs.values():
            self.assertNotIn(q,past)
            self.assertFalse(any(ba.prior.mask(q)) or g.old.baseline.mask(q))
        for line in (g.ROOT/'families.txt').read_text().splitlines():
            self.assertFalse(any(line.split('|')[0] in q for q in past))
        self.assertEqual(Counter(x[1] for x in cs.values()),{0:56,1:48,2:56})
        for i in range(1,145,2):
            self.assertEqual(cs[i][0].replace('笑话','故事'),cs[i+1][0])
        for i in range(1,145,12):
            for j in range(6):
                self.assertTrue(cs[i+j+6][0].endswith(cs[i+j][0]))

class Metrics(unittest.TestCase):
    def test_correct(self):
        from route_bg_report import correct
        cs=g.cases()
        self.assertTrue(correct(dict(route=2,kind=0),cs[1]))
        self.assertFalse(correct(dict(route=2,kind=1),cs[1]))
        self.assertTrue(correct(dict(route=1),cs[3]))
        self.assertFalse(correct(dict(route=1),cs[5]))
        self.assertFalse(correct(dict(route=-1),cs[5]))
        self.assertTrue(correct(dict(route=2,kind=3),cs[160]))

    def test_archive(self):
        from route_bg_report import report
        d=report()
        for t in ('1/','2/'):
            self.assertEqual(d[t+'all']['n'],160)
            self.assertEqual(d[t+'play']['recall'],[67,68])
            self.assertEqual(d[t+'direct']['attempt'],[])
            self.assertEqual(d[t+'chat']['attempt'],[])
            self.assertEqual(len(d[t+'recall']['valid']),48)
            self.assertEqual(d[t+'triples'],d[t+'play']['valid'])
            self.assertEqual(len(d[t+'create']['valid']),5)
