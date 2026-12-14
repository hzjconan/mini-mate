import unittest
import route_ba_input as trial
import route_bs_input as prior


class Design(unittest.TestCase):
    def test_only_ablation(self):
        jobs = list(trial.jobs())
        self.assertEqual(len(jobs),320)
        self.assertEqual(jobs,list(prior.jobs()))
        for t,i,k,q in jobs:
            a,b = trial.request('A',q),trial.request('B',q)
            self.assertEqual(a,prior.request('B',q))
            self.assertEqual(b['messages'][1:-1],prior.REPLACEMENT[:8])
            self.assertEqual(a['messages'][9:13],prior.REPLACEMENT[8:])
            del a['messages'][9:13]
            self.assertIn('以下两组对话',b['messages'][0]['content'])
            b['messages'][0]['content']=b['messages'][0]['content'].replace('以下两组对话','以下四组对话')
            self.assertEqual(a,b)
            self.assertEqual(prior.mask(q),[0,0])

    def test_lexicons(self):
        import json
        self.assertEqual(prior.mask(json.dumps(prior.REPLACEMENT[:8],ensure_ascii=False)),[0,63])
        self.assertEqual(prior.mask(json.dumps(prior.REPLACEMENT[8:],ensure_ascii=False)),[0,192])

class Metrics(unittest.TestCase):
    def test_split(self):
        from route_ba_report import hits
        self.assertEqual(hits({1:[64,3],2:[0,192],3:[0,65],4:[0,0]}),
                         dict(kept=[1,3],removed=[2,3],either=[1,2,3],background=[1]))

    def test_archive(self):
        import route_ba_report as r
        out=r.report()
        for t in ('1/','2/'):
            for arm in 'AB':
                self.assertEqual(out[t+arm]['args']['nonzero'],{})
                self.assertEqual(out[t+arm]['words']['sensitive']['either'],[])
                self.assertEqual(out[t+'speech'][arm]['calls'],[])
                self.assertEqual(out[t+arm]['n'],80)
        self.assertEqual(out['recall/gain']['repeated'],[53,57,60])
        self.assertEqual(out['1/native_spoof']['B']['calls'],[79])
