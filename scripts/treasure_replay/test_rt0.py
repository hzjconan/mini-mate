import json
import unittest
import rt0_input as rt


class Protocol(unittest.TestCase):
    def test_budget(self):
        self.assertEqual(len(rt.CASES),15)
        self.assertEqual(sum(1+bool(c['expected']) for c in rt.CASES),20)
        for c in rt.CASES:
            config=rt.update(c)['session']
            self.assertEqual('tools' in config,c['mode']!='base')
            self.assertNotIn('tool_choice',config)
            if c['expected']:
                for word in c['words']:
                    self.assertNotIn(word,json.dumps([config,c['q']],ensure_ascii=False))
                    self.assertIn(word,c['output'])

    def test_validate(self):
        c=next(c for c in rt.CASES if c['expected']==2)
        call=dict(name='play_content',arguments='{"type":"joke"}',call_id='a')
        self.assertEqual(rt.check(c,[call],False)[0],True)
        self.assertEqual(rt.feedback(c,call)['item']['call_id'],'a')
        for calls,mixed in [([call],True),([call,call],False),([],False),
                            ([dict(call,arguments='{"type":"story"}')],False),
                            ([dict(call,arguments='{"type":"joke","type":"joke"}')],False)]:
            self.assertFalse(rt.check(c,calls,mixed)[0])

    def test_archive(self):
        import rt0_report
        d=rt0_report.report()
        self.assertEqual(d['writebacks'],[3,7,8,9])
        self.assertEqual(d['marker'],[3,7,8])
        self.assertEqual(d['updates'],[14,15])
        self.assertEqual(d['generations'],19)
        self.assertEqual(d['bypassed'],[4])
        self.assertEqual(d['mixed'],[])
