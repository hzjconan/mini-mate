import unittest
import route_bd_input as baseline
import route_bq_input as trial


class Comparison(unittest.TestCase):
    def test_fixed_requests(self):
        self.assertEqual(list(baseline.jobs()),list(trial.jobs()))
        self.assertEqual(len(list(trial.jobs())),320)
        self.assertEqual(trial.cases(),baseline.cases())
        self.assertIs(trial.Parser,baseline.Parser)
        for t,i,k,q in trial.jobs():
            a = baseline.request(k,q)
            self.assertEqual(a['model'],'qwen4-35b-a3b')
            self.assertEqual(trial.request(k,q),dict(a,model='qwen3.8-flash'))

    def test_replay(self):
        from route_bq_report import report
        out=report()
        for t in ('1/','2/'):
            for arm in 'AB':
                r=out[t+arm]
                self.assertEqual(r['timing']['n'],80)
                self.assertEqual(sum(v[2] for v in r['template']),len(r['joint']))
                self.assertEqual(sum(v[2] for v in r['topic']),len(r['joint']))
                self.assertEqual(out[t+'negative']['missing'],[])
                self.assertEqual(len(out[t+'recall'][arm]['valid']),8)
        self.assertEqual(out['joint/gain']['repeated'],[305,341,343])
        self.assertEqual(out['repeated/B/joint']['loss'],[])
