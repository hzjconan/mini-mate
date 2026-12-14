import unittest
import json
import route_bf_input as f


class Design(unittest.TestCase):
    def test_only_examples(self):
        jobs = list(f.jobs())
        self.assertEqual(len(jobs),320)
        for t,i,k,q in jobs:
            a,b = f.request('A',q),f.request('B',q)
            self.assertEqual(a,f.rb.request('B',q))
            messages=b['messages']
            self.assertEqual(messages[1:-1],f.EXAMPLES)
            self.assertNotIn(q,[m.get('content') for m in f.EXAMPLES])
            self.assertFalse(f.matches_example(q))
            del messages[1:-1]
            messages[0]['content']=messages[0]['content'].removesuffix(f.NOTICE)
            self.assertEqual(a,b)

    def test_examples(self):
        for i,m in enumerate(f.EXAMPLES):
            if 'tool_calls' in m:
                call=m['tool_calls'][0]
                self.assertEqual(f.EXAMPLES[i+1]['tool_call_id'],call['id'])
                p=f.Parser()
                p.feed({'tool_calls':[dict(call,index=0)]},1)
                self.assertTrue(p.finish('tool_calls')['route'] in (1,2))

    def test_copy(self):
        p=f.Parser()
        p.feed({'content':'小水獭'},1)
        self.assertEqual(p.finish('stop')['example_text'],1)
        p=f.Parser()
        p.feed({'tool_calls':[dict(f.EXAMPLES[5]['tool_calls'][0],index=0)]},1)
        self.assertEqual(p.finish('tool_calls')['example_args'],1)

    def test_archive(self):
        from route_bf_report import report
        out=report()
        for t in ('1/','2/'):
            self.assertEqual(len(out[t+'recall']['B']['valid']),9)
            self.assertEqual(out[t+'play']['B']['type_fail'],[72])
            self.assertEqual(out[t+'speech']['paired']['missing'],[])
            for k in 'AB':
                self.assertEqual(out[t+'speech'][k]['calls'],[])
                self.assertEqual(out[t+k]['n'],80)
