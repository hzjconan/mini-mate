import json
import unittest
import share_input as trial


class ShareTests(unittest.TestCase):
    def test_coverage(self):
        self.assertEqual(len(trial.CASES),24)
        self.assertEqual(len(list(trial.jobs())),48)
        for k in range(1,5):
            self.assertEqual(sum(c[0][0]==k for c in trial.CASES),3)
        for i,(gold,dialog) in enumerate(trial.CASES):
            payload=trial.request(i)
            self.assertEqual(json.loads(payload['messages'][1]['content']),dialog)
            for n in gold[1]+([gold[2]] if gold[2] else []):
                self.assertEqual(dialog[n-1][1],'用户')
            self.assertEqual(trial.score(i,gold)['exact'],1)

    def test_fail_closed(self):
        for bad in ['{}','[]','{"kind":1,"body":[true],"answer":0,"original":0}',
                    '{"kind":0,"body":[],"answer":0,"original":1}',
                    '{"kind":1,"body":[1,1],"answer":0,"original":0}',
                    '{"kind":0,"kind":1,"body":[1],"answer":0,"original":0}']:
            with self.assertRaises(ValueError):
                trial.parse(0,bad)

    def test_source(self):
        self.assertEqual(trial.score(0,[1,[2],0,0])['assistant'],1)
        self.assertEqual(trial.score(12,[1,[1],0,0])['false_save'],1)
        self.assertEqual(trial.score(0,[1,[1],0,1])['false_author'],1)

    def test_archive(self):
        import share_report as report
        result=report.report()
        self.assertEqual(result['changed'],[])
        for summary in result['rounds']:
            self.assertTrue(summary['passed'])
            self.assertEqual(summary['misses'],[1])
            self.assertEqual(summary['answers'],6)

    def test_risk_blocks(self):
        import share_report as report
        rows=[dict(id=i+1,error=0,pred=gold) for i,(gold,_) in enumerate(trial.CASES)]
        rows[0]['pred']=[1,[1,2],0,0]
        self.assertFalse(report.summary(rows)['passed'])
        rows[0]['pred']=trial.CASES[0][0]
        rows[18]['pred']=[1,[3],0,0]
        self.assertEqual(report.summary(rows)['false_save'],[19])
        self.assertFalse(report.summary(rows)['passed'])
