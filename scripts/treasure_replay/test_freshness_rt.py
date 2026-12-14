import json
import unittest
import freshness_rt_input as rt
import freshness_input as sa


class Schedule(unittest.TestCase):
    def test_match(self):
        self.assertEqual(rt.SESSION['session']['instructions'],sa.PROMPT)
        self.assertEqual(rt.SESSION['session']['modalities'],['text'])
        self.assertIsNone(rt.SESSION['session']['turn_detection'])
        self.assertEqual(list(rt.jobs()),list(sa.jobs()))
        self.assertEqual(len(list(rt.inputs())),60)
        for t,s,i in rt.jobs():
            body,create = rt.frames(i)
            self.assertEqual(body['item']['role'],'user')
            self.assertEqual(body['item']['content'],[dict(type='input_text',text=sa.PLAN['user'][int(i>1)])])
            self.assertEqual(create,dict(type='response.create'))

    def test_archive(self):
        import freshness_rt_report as rt_report
        result=rt_report.report()
        self.assertEqual(result['pooled_unique'],60)
        self.assertEqual(result['exact_totals']['windows'],48)
        self.assertEqual(result['pair_counts']['across'],1500)
        self.assertEqual(result['first_pairs']['n'],15)
        self.assertEqual(len(result['first_pairs']['flagged']),6)
        self.assertEqual(result['nearby'],[])
        self.assertEqual(result['human'],'pending')
