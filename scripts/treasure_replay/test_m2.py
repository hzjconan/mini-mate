import unittest
import m2_input as m


class Matrix(unittest.TestCase):
    def test_schedule(self):
        jobs=list(m.jobs())
        self.assertEqual(len(set(jobs)),64)
        for t in (1,2):
            for pos in range(4):
                arms=[a for rnd,n,a in jobs if rnd==t][pos::4]
                self.assertEqual(sorted(arms),list('AABBCCDD'))

    def test_inputs(self):
        for i in range(8):
            self.assertEqual(m.encode(i,'D'),m.base.encode(32+i,1))
            for solo,mixed in [('A','B'),('C','D')]:
                a,b=[m.request(i,k) for k in (solo,mixed)]
                self.assertEqual(a['messages'][0],b['messages'][0])
                self.assertEqual(a['response_format'],b['response_format'])
                self.assertIn(m.base.CASES[32+i]['turns'][2][0],a['messages'][1]['content'])
            for x,y in [('A','C'),('B','D')]:
                a,b=[m.request(i,k) for k in (x,y)]
                self.assertEqual(a['messages'][1],b['messages'][1])
                self.assertEqual(m.props(a)['treasures'],m.props(b)['treasures'])
                self.assertEqual(list(m.props(a)),['treasures'])

    def test_spans(self):
        item=dict(kind=2,body=[2],answer=0,original=0)
        self.assertTrue(m.score(0,'A',dict(treasures=[item]))['hit'])
        self.assertFalse(m.score(0,'B',dict(treasures=[item]))['hit'])
        self.assertTrue(m.score(0,'B',dict(treasures=[]))['empty'])
        self.assertFalse(m.score(0,'A',dict(treasures=[dict(item,body=[3])]))['valid'])
        self.assertFalse(m.score(0,'B',dict(treasures=[dict(item,body=[True])]))['valid'])

    def test_pairs(self):
        import m2_report as rep
        rows=[dict(id=i,a=a,hit=int((i==3 and a=='B') or (i==5 and a=='D')))
              for i in range(1,9) for a in m.ARMS]
        self.assertEqual(rep.pairs(rows,'B','D'),dict(delta=0,x_only=[3],y_only=[5]))
        with self.assertRaises(ValueError):
            rep.pairs(rows[:-1],'B','D')

    def test_archive(self):
        import m2_report as report
        rows=report.read()
        for a,count in zip(m.ARMS,[15,13,10,1]):
            result=report.summary([r for r in rows if r['a']==a])
            self.assertEqual(len(result['hits']),count)
        self.assertEqual(report.summary([r for r in rows if r['a']=='B'])['false_author'],[5,6])
