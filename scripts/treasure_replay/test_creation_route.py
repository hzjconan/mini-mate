import json
import unittest
import creation_route_input as c


class Inputs(unittest.TestCase):
    def test_design(self):
        cs = c.cases()
        self.assertEqual(len(set(v[0] for v in cs.values())),80)
        old = {v[0] for v in c.previous.cases().values()}
        self.assertFalse(old & {v[0] for v in cs.values()})
        jobs=list(c.jobs())
        self.assertEqual(len(jobs),320)
        first={}
        for (t,i,k,q),(u,j,l,s) in zip(jobs[::2],jobs[1::2]):
            self.assertEqual((t,i,q),(u,j,s))
            self.assertNotEqual(k,l)
            if t==1:
                first[i]=k
            else:
                self.assertNotEqual(k,first[i])
            a,b=c.request('A',q),c.request('B',q)
            self.assertEqual(a,c.previous.request('B',q))
            self.assertEqual(a['messages'][-1],b['messages'][-1])
            self.assertEqual(a['messages'][0]['content'].split(c.rb.RULES)[0],
                             b['messages'][0]['content'].split(c.RULES)[0])
            for key in ('model','max_tokens','tool_choice','enable_thinking','stream_options'):
                self.assertEqual(a[key],b[key])
        self.assertEqual(list(first.values()).count('A'),40)

    def test_no_cross_arm_mutation(self):
        a=json.dumps(c.request('A','test'))
        c.request('B','test')
        self.assertEqual(a,json.dumps(c.request('A','test')))
        self.assertNotIn('fresh',a)

    def test_examples(self):
        for k in 'AB':
            for m in c.request(k,'test')['messages']:
                for call in m.get('tool_calls',[]):
                    p=c.Parser(k)
                    p.feed(dict(tool_calls=[dict(call,index=0)]),1)
                    self.assertGreater(p.finish('tool_calls')['route'],0)

    def test_protocol(self):
        def score(args,arm='B',text=''):
            p=c.Parser(arm)
            p.feed(dict(content=text,tool_calls=[dict(id='x',index=0,type='function',
                   function=dict(name='play_content',arguments=args))]),1)
            return p.finish('tool_calls')
        self.assertEqual(score('{"type":"story","fresh":true}')['fresh'],1)
        self.assertEqual(score('{"type":"story"}','A')['route'],2)
        for args in ('{"type":"story"}','{"type":"story","fresh":0}',
                     '{"type":"story","fresh":true,"fresh":false}'):
            self.assertEqual(score(args)['route'],-1)
        self.assertEqual(score('{"type":"story","fresh":true}',text='好')['error'],2)

class Scoring(unittest.TestCase):
    def test_path_and_detail(self):
        import creation_route_report as s
        cases=c.cases()
        row=dict(route=2,kind=1,fresh=0,purpose=-1)
        self.assertTrue(s.path(row,cases[2]))
        self.assertFalse(s.detail(row,cases[2]))
        self.assertFalse(s.path(row,cases[3]))
        self.assertTrue(s.path(dict(route=0),cases[3]))
        self.assertFalse(s.detail(dict(route=1,purpose=1),cases[6]))
        self.assertTrue(s.detail(dict(route=1,purpose=2),cases[8]))
        self.assertTrue(s.path(dict(route=0),cases[9]))

    def test_archive(self):
        import creation_route_report as s
        d=s.report()
        for t in ('1/','2/'):
            for arm in 'AB':
                self.assertEqual(d[t+'all'][arm]['timing']['n'],80)
                self.assertEqual(d[t+'control'][arm]['calls'],[])
            self.assertEqual(len(d[t+'point']['B']['qualified']),16)
            self.assertEqual(len(d[t+'free']['B']['direct']),7)
            self.assertEqual(d[t+'required']['B']['valid'],d[t+'required']['B']['qualified'])
        self.assertEqual(d['2/exclude']['B']['recall'],[41,59])
