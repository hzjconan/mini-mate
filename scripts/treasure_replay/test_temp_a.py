import unittest
from collections import Counter
import temp_a_input as a


class Design(unittest.TestCase):
    def test_schedule(self):
        jobs=list(a.jobs())
        self.assertEqual(len(jobs),180)
        for t in (1,2):
            seq=[k for turn,i,k,q in jobs if turn==t]
            self.assertEqual(len(seq),90)
            for p in range(3):
                self.assertEqual(Counter(seq[p::3]),{'A':10,'B':10,'C':10})
            self.assertEqual(len(set(''.join(seq[i:i+3]) for i in range(0,90,3))),6)
        for i in range(30):
            orders=[[k for turn,j,k,q in jobs if turn==t and j==i] for t in (1,2)]
            self.assertEqual(orders[0],orders[1][::-1])
        for t,i,k,q in jobs:
            frames=a.frames(k,q)
            self.assertEqual(frames[0]['session'].pop('temperature'),dict(A=.6,B=.9,C=1.2)[k])
            self.assertEqual(frames,a.old.frames(q))

    def test_tags(self):
        good='<user:calm><emo:gentle>好。<act:nod><emo:happy>嗯！'
        self.assertFalse(any(a.tags(good).values()))
        self.assertTrue(a.tags('你好。')['missing_user'])
        self.assertTrue(a.tags('<user:calm>你好。')['missing_emo'])
        self.assertTrue(a.tags('<user:calm><emo:happy>好。再见。')['sentence_gap'])
        self.assertTrue(a.tags('<user:calm><emo:bad>好')['bad_value'])
        self.assertTrue(a.tags('<user:calm><emo:happy>好<act:foo>')['bad_value'])
        self.assertTrue(a.tags('<user:calm><emo:happy>好</emo>')['malformed'])
        self.assertTrue(a.tags('<cmd:photo>')['cmd'])

    def test_blind(self):
        sample=a.blind()
        self.assertEqual(len(set(sample)),30)
        for k in 'ABC':
            cases=[(t,i) for t,i,arm in sample if k==arm]
            self.assertEqual(len(cases),10)
            self.assertEqual(sum(i%2 for t,i in cases),5)
            self.assertEqual(sum(t==1 for t,i in cases),5)

class Scoring(unittest.TestCase):
    def test_blind_ratings(self):
        import temp_a_report as r
        scores=[[2,2,3,2,0] for _ in range(30)]
        self.assertEqual(r.human(scores)['A']['distinct'],10)
        scores[0][-1]=2
        with self.assertRaises(ValueError):
            r.human(scores)

    def test_archive(self):
        import temp_a_report as r
        d=r.report()
        self.assertEqual(d['echoed'],180)
        for t in (1,2):
            for arm in 'ABC':
                x=d[f'{t}/{arm}']
                self.assertEqual(x['usable'],30)
                self.assertEqual(x['pairs']['n'],435)
                self.assertEqual(x['pairs']['flagged'],sum(x[n] for n in ('fixed','varied','cross')))
                self.assertEqual(x['command'],0)
                self.assertEqual(len(x['tens']),3)

class BlindArchive(unittest.TestCase):
    def test_submitted_ratings(self):
        import temp_a_report as r
        scores=r.report()['human']
        self.assertEqual([scores[k]['distinct'] for k in 'ABC'],[6,7,9])
        self.assertEqual([scores[k]['fun'][2] for k in 'ABC'],[8,7,6])
        self.assertEqual([scores[k]['distinct_fun'] for k in 'ABC'],[4,4,5])
