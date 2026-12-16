import json
import unittest
import phase4d as p


class Phase4D(unittest.TestCase):
    def test_counterbalanced(self):
        jobs = list(p.jobs())
        self.assertEqual(len(jobs), 128)
        self.assertEqual(len(set(jobs)), 128)
        for i in range(1, 17):
            arms = [[a for t,n,a in jobs if t == r and n == i] for r in [1, 2]]
            self.assertEqual(arms[0], arms[1][::-1])

    def test_isolated_inputs(self):
        for r,n,a in p.jobs():
            req = p.request(r,n,a)
            self.assertEqual(req['model'], 'qwen3.8-flash')
            self.assertEqual(len(req['messages']), 2)
            self.assertNotIn('family',p.encoded(req).decode())
            self.assertEqual(req['response_format']['json_schema']['strict'], True)
            self.assertEqual(req['messages'][1]['content'],p.request(r,n,'A')['messages'][1]['content'])
            self.assertNotIn('description',p.request(1,1,'A')['response_format']['json_schema']['schema']['properties']['share']['items']['properties'])

    def test_references(self):
        lines = ['开场。题目？','答案。']
        self.assertEqual(p.resolve('A', lines, [1,2]), ('开场。题目？答案。',[1,2]))
        self.assertEqual(p.resolve('C', lines, ['1.2']), ('题目？',[1]))
        self.assertEqual(p.resolve('B', lines, [dict(turn=1,quote='题目')]), ('题目',[1]))
        for arm,refs in [('A',[True]), ('A',[2,1]), ('C',['1.4']), ('C',['1.2','1.2']),
                         ('B',[dict(turn=1,quote='题目改')]), ('D',[dict(turn=1,quote='。')])]:
            with self.assertRaises(ValueError):
                p.resolve(arm,lines,refs)
        with self.assertRaises(ValueError):
            p.resolve('B',['不不不'],[dict(turn=1,quote='不不')])

    def test_guard_and_leak(self):
        result = p.example(1,1,'A')
        self.assertEqual(p.score(1,1,'A',result)[0]['ok'],1)
        share = result['share'][0]
        for key,value in [('token','invalid'),('source','assistant'),('risk','unsafe'),
                          ('withdrawn',True),('body',[2,1]),('complete',False)]:
            reply = dict(result,share=[dict(share,**{key:value})])
            self.assertEqual(p.score(1,1,'A',reply)[0]['accepted'],0)
        self.assertEqual(p.score(1,7,'A',dict(result,share=None,summary='谜底是梳子'))[0]['leak'],1)
        self.assertEqual(p.score(1,7,'A',dict(result,share=None))[0]['ok'],0)
        self.assertEqual(p.score(1,16,'A',dict(result,share=None))[0]['ok'],1)

    def test_ceiling(self):
        self.assertEqual(p.representable(2,'A'),False)
        self.assertEqual(p.representable(2,'C'),True)
        self.assertEqual(p.representable(3,'C'),False)
        self.assertEqual(p.representable(3,'D'),True)
        self.assertEqual(p.representable(7,'B'),True)
        self.assertEqual(p.representable(7,'A'),False)

    def test_frozen_and_invalid(self):
        self.assertRaises(ValueError,p.parse,'{"share":null,"share":[]}')
        self.assertEqual(p.inputs(),p.inputs())
        self.assertNotIn('答案',json.dumps(p.score(1,1,'A',p.example(1,1,'A'))[0],ensure_ascii=False))
        with self.assertRaises(ValueError):
            p.report([])

    def test_pairs(self):
        proof = {(1,1,'D'):(('abc','',''),'同义描述'),
                 (1,2,'D'):(('abc','',''),'同义描述'),
                 (1,4,'D'):(('abd','',''),'同义描述'),
                 (1,5,'D'):(('axz','',''),'不同')}
        self.assertEqual(p.pair_signals(proof,1,'D'),[1,-1,0,1,1])
        self.assertEqual(p.pair_signals({},2,'B'),[-1]*5)
