import unittest
from collections import Counter
import route_bt_input as trial


class Design(unittest.TestCase):
    def test_material(self):
        old = {q for _,_,_,q in trial.previous.jobs()} | {q for _,_,_,q in trial.prior.jobs()}
        cs = trial.cases()
        self.assertEqual(Counter(v[1] for v in cs.values()),dict(joke=24,story=24,
                          reject=8,quote=8,recall=8,legacy_story=5,legacy_spoof=3))
        new = [q for i,(q,_,_) in cs.items() if i>=201]
        self.assertEqual(len(set(new)),72)
        self.assertFalse(old.intersection(new))
        for i in range(201,265,2):
            self.assertEqual(cs[i][0].replace('笑话','故事'),cs[i+1][0])
        for q in new:
            self.assertFalse(any(trial.prior.prior.mask(q)))

    def test_only_type(self):
        jobs = list(trial.jobs())
        self.assertEqual(len(jobs),320)
        first = {}
        for (t,i,k,q),(u,j,l,s) in zip(jobs[::2],jobs[1::2]):
            self.assertEqual((t,i,q),(u,j,s))
            self.assertNotEqual(k,l)
            if t==1:
                first[i]=k
            else:
                self.assertNotEqual(first[i],k)
            a,b = trial.request('A',q),trial.request('B',q)
            self.assertEqual(a,trial.prior.request('B',q))
            a['messages'][1]['content']='想听一则跟孔雀有关的故事。'
            a['messages'][2]['tool_calls'][0]['function']['arguments']='{"type":"story"}'
            self.assertEqual(a,b)
        self.assertEqual(Counter(first.values()),{'A':40,'B':40})

class Metrics(unittest.TestCase):
    def test_types(self):
        from route_bt_report import correct
        self.assertTrue(correct(2,1,'story',1))
        self.assertFalse(correct(2,0,'story',1))
        self.assertFalse(correct(-1,1,'story',1))
        self.assertFalse(correct(1,-1,'story',1))
        self.assertTrue(correct(0,-1,'quote',-1))
        self.assertTrue(correct(1,-1,'recall',-1))

    def test_archive(self):
        from route_bt_report import report
        out=report()
        self.assertEqual(out['story/gain']['repeated'],[212,214,244,246])
        for t in ('1/','2/'):
            for k in 'AB':
                self.assertEqual(out[t+k]['timing']['n'],80)
                for group in ('quote','reject'):
                    self.assertEqual(out[t+group][k]['attempts'],[])
            self.assertEqual(out[t+'story']['loss'],[])
