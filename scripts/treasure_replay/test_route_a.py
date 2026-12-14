import unittest
import route_a_input as a


class Route(unittest.TestCase):
    def test_stream(self):
        for text in ('<D>晚安。','<S>辛苦啦！'):
            for j in range(len(text)+1):
                p = a.Parser()
                p.feed(text[:j], 10)
                p.feed(text[j:], 20)
                r = p.finish()
                self.assertEqual(p.spoken, text[3:])
                self.assertEqual(r['first'], 10 if j>3 else 20)
                self.assertEqual(r['sentence'],10 if j==len(text) else 20)
                self.assertEqual(r['route'],0 if 'D' in text else 3)

    def test_control(self):
        for text,route in [('<P>',2),('<R>{"focus":"蜗牛","alias":"小蜗","phrase":"蜗牛赛跑"}',1)]:
            p = a.Parser()
            for c in text:
                p.feed(c, 1)
            self.assertEqual(p.finish()['route'],route)
            self.assertFalse(p.spoken)

    def test_invalid(self):
        for text in ['<D','<D>','<P>回答','<R>{','<Q>','直接说','<D><D>好','<D>好<R>','<S>{"focus":"偷跑"}','<R>{"focus":"重复","focus":"词"}','<D>route']:
            p = a.Parser()
            for c in text:
                p.feed(c,1)
            self.assertEqual(p.finish()['route'],-1)
            self.assertNotIn('<', p.spoken)
            self.assertNotIn('route', p.spoken)

    def test_budget(self):
        jobs = list(a.jobs())
        self.assertEqual(len(jobs),248)
        for i in range(1,49):
            self.assertEqual([k for _,j,k,_ in jobs if j==i],list('ABBA' if i%2 else 'BAAB'))

class Metrics(unittest.TestCase):
    def test_missing(self):
        from route_a_report import compare
        def row(i,v,r):
            return dict(id=i,raw=3,first=v,route=r,sentence=None,ms=20,tokens=7,
                        hit=1,miss=3,prompt=4,prefix=None)
        out = compare([row(1,4,0),row(2,7,0)],[row(1,9,3),row(2,None,1)])
        self.assertEqual(out['delta'], [5,5])
        self.assertEqual(out['missing'],[2])
        self.assertEqual(out['A']['first'],[4,4])
        self.assertEqual(out['all_B']['tokens'],14)

    def test_partial_archive(self):
        from route_a_report import report
        out = report(resumed=False)
        self.assertEqual(out[1]['all']['n'],72)
        self.assertEqual(out[2]['all']['n'],69)
        self.assertEqual(len(out[2]['missing_calls']),8)
        self.assertEqual(out[2]['missing_calls'][0],(64,'B'))
        self.assertEqual(out[1]['chat_pairs']['B']['n'],21)
        self.assertEqual(out[2]['chat_pairs']['B']['n'],23)
        self.assertEqual(out[2]['partial'],[40])

    def test_resumed(self):
        from route_a_report import report
        out = report()
        self.assertEqual(out[2]['all']['n'],72)
        self.assertEqual(out[2]['missing_calls'],[])
        self.assertEqual(len(out[2]['spoof']),4)
        self.assertEqual(len(out[2]['invalid']),15)
