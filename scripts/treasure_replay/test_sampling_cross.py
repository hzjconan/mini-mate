import unittest
from collections import Counter
import sampling_cross_input as c


class Schedule(unittest.TestCase):
    def test_design(self):
        jobs=list(c.jobs())
        self.assertEqual(len(jobs),240)
        for t in (1,2):
            for k in c.ARMS:
                selected=[q for turn,i,a,q in jobs if t==turn and k==a]
                self.assertEqual(selected.count(c.base.old.FIXED),10)
                self.assertEqual(len(set(selected)),11)
            for j in range(6):
                self.assertLessEqual(max(Counter(k for turn,i,k,q in jobs[j::6] if t==turn).values()),4)
        for i in range(20):
            seq=[[k for turn,n,k,q in jobs if n==i and t==turn] for t in (1,2)]
            self.assertEqual(seq[0],seq[1][::-1])
            self.assertCountEqual(seq[0],c.ARMS)
        for t,i,k,q in jobs:
            u=c.frames(k,q)
            self.assertEqual([u[0]['session'].pop(x) for x in ('temperature','top_k')],c.ARMS[k])
            self.assertEqual(u,c.base.old.frames(q))

    def test_blind(self):
        ids=c.blind()
        self.assertCountEqual(ids,[(t,i,k) for t,i,k,q in c.jobs()])
        for n in range(0,240,30):
            page=ids[n:n+30]
            self.assertEqual(Counter(k for _,_,k in page),dict.fromkeys(c.ARMS,5))
            self.assertEqual(sum(i%2 for _,i,_ in page),15)
            self.assertEqual(sum(t==1 for t,_,_ in page),15)

class Scoring(unittest.TestCase):
    def test_repeat_across_batches(self):
        import sampling_cross_report as r
        scores=[[2,2,3,2,0] for _ in c.blind()]
        result=r.human(scores)
        self.assertEqual(result['A']['qualifying'],40)
        self.assertEqual(result['A']['mean_ten'],10)
        for i in range(1,240):
            scores[i][4]=i
        result=r.human(scores)
        self.assertEqual(result['F']['distinct'],1)
        self.assertEqual(result['F']['windows'],36)
        self.assertEqual(result['F']['tens'],[1]*4)
        self.assertEqual(result['B']['max_family'],40)
        scores[1][4]=2
        with self.assertRaises(ValueError):
            r.human(scores)

    def test_unfunny(self):
        import sampling_cross_report as r
        scores=[[2,2,1,2,0] for _ in c.blind()]
        out=r.human(scores)
        self.assertEqual(out['D']['distinct'],40)
        self.assertEqual(out['D']['mean_ten'],0)
        self.assertEqual(out['D']['adjacent'],0)

    def test_archive(self):
        import sampling_cross_report as r
        out=r.report()
        self.assertEqual(out['confirmed'],240)
        for k in c.ARMS:
            self.assertEqual(out[k]['usable'],40)
            self.assertEqual(out[k]['pairs']['n'],780)
            for t in (1,2):
                self.assertEqual(out[f'{t}/{k}']['pairs']['n'],190)

class Submitted(unittest.TestCase):
    def test_ratings(self):
        from sampling_cross_report import report
        result=report()['human']
        self.assertEqual([result[k]['mean_ten'] for k in c.ARMS],[3,3.25,4.25,4.5,4,3.75])
        self.assertEqual(result['k_effect'],[.25,.25,-.25])
        self.assertEqual(result['global_groups'],97)
        for k in c.ARMS:
            self.assertEqual(result[k]['hits'],0)
            self.assertEqual(sum(result[k]['lexical_check']),780)
            self.assertEqual(sum(result[k]['fun']),40)
