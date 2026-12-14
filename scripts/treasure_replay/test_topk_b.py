from collections import Counter
import unittest
import topk_b_input as b


class Design(unittest.TestCase):
    def test_single_factor(self):
        jobs=list(b.jobs())
        self.assertEqual(len(jobs),180)
        for t,i,k,q in jobs:
            payload=b.frames(k,q)
            self.assertEqual(payload[0]['session'].pop('top_k'),dict(A=20,B=50,C=100)[k])
            self.assertEqual(payload,b.base.old.frames(q))
            self.assertTrue({'temperature','top_p','seed','tools'}.isdisjoint(payload[0]['session']))
        for t in (1,2):
            seq=[k for turn,i,k,q in jobs if turn==t]
            for p in range(3):
                self.assertEqual(Counter(seq[p::3]),{'A':10,'B':10,'C':10})

    def test_blind(self):
        self.assertCountEqual(b.blind(),b.base.blind())
        self.assertNotEqual(b.blind(),b.base.blind())

    def test_echo(self):
        self.assertEqual(b.echo('B',dict(top_k=50,temperature=0.6,top_p=0.95)),(50,0.6,0.95))
        self.assertEqual(b.echo('C',{}),(None,None,None))
        with self.assertRaises(ValueError):
            b.echo('B',dict(top_k=20))

class Scoring(unittest.TestCase):
    def test_blind_order(self):
        import temp_a_report as scoring
        rows=[[2,2,3 if k=='B' else 1,2,0] for _,_,k in b.blind()]
        scores=scoring.human(rows,b.blind())
        self.assertEqual([scores[k]['distinct_fun'] for k in 'ABC'],[0,10,0])

    def test_archive(self):
        import topk_b_report as s
        d=s.report()
        self.assertEqual(d['echoed'],180)
        for k in 'ABC':
            self.assertEqual(d[k]['usable'],60)
            for t in (1,2):
                v=d[f'{t}/{k}']
                self.assertEqual(v['pairs']['n'],435)
                self.assertEqual(v['pairs']['flagged'],v['fixed']+v['varied']+v['cross'])
                self.assertEqual(len(v['tens']),3)

    def test_ratings(self):
        from topk_b_report import report
        result=report()
        for k,n,p in zip('ABC',[3,5,10],[22,9,0]):
            self.assertEqual(result['human'][k]['distinct_fun'],n)
            self.assertEqual(result['human'][k]['fun'],[0,0,10])
            check=result['blind_pairs'][k]
            self.assertEqual(check['both']+check['human_only'],p)
            self.assertEqual(sum(check.values()),45)
