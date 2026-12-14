import unittest
import gate_input as g


class Gate(unittest.TestCase):
    def test_jobs(self):
        jobs = list(g.jobs())
        self.assertEqual(len(jobs), 336)
        self.assertEqual(len(set(q for t,i,k,q in jobs)), 72)
        for i in range(1,73):
            arms = [[k for turn,j,k,q in jobs if j == i and turn == t] for t in [1,2]]
            if i <= 48:
                self.assertCountEqual(arms, [['A','G','B'],['G','B','A']])
            else:
                self.assertEqual(arms, [['G'],['G']])

    def test_parse(self):
        self.assertEqual(g.parse('{"route":"direct"}'), (0,1))
        self.assertEqual(g.parse('{"route":"recall","focus":"蜗牛","alias":"小蜗","phrase":"蜗牛坐车"}'), (1,1))
        self.assertEqual(g.parse('{"route":"play"}'), (2,1))
        self.assertEqual(g.parse('{"route":"associate"}'), (-1,0))
        self.assertEqual(g.parse('{"route":"direct","route":"recall"}'), (-1,0))
        self.assertEqual(g.parse('[]'), (-1,0))

class Metrics(unittest.TestCase):
    def test_serial(self):
        from gate_report import stats
        def row(n):
            return dict(first=n, sentence=None, ms=n, tokens=7, prompt=5, hit=2, miss=3)
        rows = [dict(A=row(1), G=row(x), B=row(100-x)) for x in [10,30,70]]
        result = stats(rows, 'GB')
        self.assertEqual(result['first'], [100,100])
        self.assertEqual(result['delta'], [99,99])
        self.assertEqual(result['tokens'], 42)
        self.assertIsNone(result['sentence'])

    def test_routes(self):
        from gate_report import classify
        data = classify({1:[3,1], 13:[2,1], 25:[1,1], 37:[0,1], 49:[-1,0], 61:[2,1]})
        self.assertEqual(data['forbidden'], [1,25])
        self.assertEqual(data['missed'], [49])
        self.assertEqual(data['wrong'], [1,13,25,49])

    def test_archive(self):
        from gate_report import report
        data = report()
        for t in ('1/', '2/'):
            self.assertEqual(data[t+'all']['G']['calls'],72)
            self.assertEqual(data[t+'all']['missed'],[])
            self.assertEqual(data[t+'chat']['GB']['calls'],48)
            self.assertEqual(len(data[t+'all']['invalid']),4)
        self.assertEqual(data['2/all']['forbidden'], [26,31])
