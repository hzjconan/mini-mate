import unittest
import route_b_input as original
import route_bp_input as trial


class Design(unittest.TestCase):
    def test_only_system(self):
        jobs = list(trial.jobs())
        self.assertEqual(len(jobs),320)
        for (t,i,k,q),(u,j,l,s) in zip(jobs[::2],jobs[1::2]):
            self.assertEqual((t,i,q),(u,j,s))
            self.assertEqual(k+l,'AB' if (i+t)%2==0 else 'BA')
            a,b = trial.request('A',q), trial.request('B',q)
            self.assertEqual(a,original.request('B',q))
            x,y = [d['messages'][0].pop('content') for d in (a,b)]
            self.assertEqual(a,b)
            self.assertLess(x.index('长度规则'), x.index('recall_memory'))
            self.assertGreater(y.index('长度规则'), y.index('recall_memory'))
            self.assertIn(original.RULES,y)
            self.assertIn(x[x.index('- 长度规则'):x.index(original.RULES)].strip(),y)

    def test_same_order(self):
        target = [(t,i,q) for t,i,k,q in original.jobs() if k=='B']
        for arm in 'AB':
            self.assertEqual([(t,i,q) for t,i,k,q in trial.jobs() if k==arm],target)

class Report(unittest.TestCase):
    def test_paired(self):
        import route_bp_report as r
        def row(i,route):
            return dict(id=i,route=route,first=2,sentence=3,ms=4,raw=1,prefix=None,
                        prompt=1,tokens=2,hit=None,miss=None)
        p = r.paired([row(1,-1),row(2,0),row(3,0)],[row(1,0),row(2,-1),row(3,0)])
        self.assertEqual(p['missing'],[1,2])
        self.assertEqual(p['A']['n'],1)
        self.assertEqual(p['delta'],[0,0])

    def test_archive(self):
        import route_bp_report as r
        data=r.report()
        self.assertEqual(data['1/recall']['loss'],[55])
        self.assertEqual(data['2/recall']['gain'],[55,58])
        self.assertEqual(data['1/recall']['B']['calls'],[53])
        self.assertEqual(data['1/recall']['B']['valid'],[])
        for t in ('1/', '2/'):
            self.assertEqual(data[t+'speech']['B']['calls'],[])
            self.assertEqual(data[t+'play']['B']['valid'],[])
