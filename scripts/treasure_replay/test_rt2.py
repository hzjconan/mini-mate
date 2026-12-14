import json
import unittest
import rt2_input as rt


class RT2(unittest.TestCase):
    def test_frozen(self):
        self.assertEqual(rt.hard.input_hash(),rt.PLAN['inputs'])
        jobs=list(rt.jobs())
        self.assertEqual(len(jobs),260)
        for t,i,body in jobs:
            update,user,create=rt.frames(body)
            self.assertNotIn('tools',update['session'])
            self.assertEqual(update['session']['instructions'],rt.PROMPT)
            self.assertEqual(json.loads(user['item']['content'][0]['text']),body)
            self.assertEqual(set(body),{'query','candidates'})
            self.assertEqual(len(body['candidates']),5)
        self.assertEqual([x[1:] for x in jobs[:130]],[x[1:] for x in jobs[130:]])

    def test_diagnostics(self):
        for text,code,ok in [('{"action":"offer","ids":"1"}',0,True),
                  ('```json\n{"action":"empty","ids":"0"}\n```',2,True),
                  ('{"action":"offer","ids":2}',4,True),
                  ('{"action":"clarify","ids":[2,4]}',4,True),
                  ('{"action":"offer","ids":[2,2]}',4,False),
                  ('{"action":"offer","ids":true}',4,False),
                  ('{"action":"offer","ids":"7"}',6,False),
                  ('{"action":"empty","ids":"0","ids":"0"}',11,False),
                  ('{"action":"clarify","ids":"1"}',9,False)]:
            r=rt.parse(text,True)
            self.assertEqual(r['error'],code)
            self.assertEqual('action' in r,ok)
        self.assertEqual(rt.parse('{"action":"empty","ids":"0"}',False),{'error':1})

class Scoring(unittest.TestCase):
    def test_protocol_vs_decision(self):
        from rt2_report import score
        rows=[]
        for case,g,targets,_ in rt.hard.jobs():
            rows.append(dict(case=case,error=0,action=(0 if g==3 else 2 if g==4 else 1),slots=targets))
        self.assertEqual(score(rows)['total'],130)
        rows[0]['error']=4
        self.assertEqual(score(rows)['total'],129)
        self.assertEqual(score(rows,relaxed=True)['total'],130)
        rows[1]['action']=0
        rows[1]['slots']=[]
        self.assertEqual(score(rows)['semantic_misses'],[rows[1]['case']])

    def test_archive(self):
        from rt2_report import report
        d=report()
        for turn in ('1','2'):
            self.assertEqual(d[turn]['strict'],d[turn]['diagnostic'])
            self.assertEqual(d[turn]['strict']['valid'],[30,30,30,30,10])
            self.assertEqual(d[turn]['strict']['outside'][1],12)
        self.assertEqual(d['both_valid'],130)
        self.assertEqual(len(d['repeat_miss']),15)
