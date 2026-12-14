import unittest
import regression_input as reg


class Regression(unittest.TestCase):
    def test_balance(self):
        jobs = list(reg.jobs())
        self.assertEqual(len(jobs), 480)
        for i in range(0, 240, 2):
            t, n, a = jobs[i]
            self.assertEqual(jobs[i+1], (1, n, 1-a))
            self.assertIn((2, n, 1-a), jobs[240::2])
            x, y = [reg.frames(n, k) for k in range(2)]
            for f in (x, y):
                self.assertEqual(f[0]['session'].pop('top_k'), 20)
                f[0]['session'].pop('temperature')
            self.assertEqual(x, y)

    def test_blind(self):
        pairs = reg.blind()
        self.assertEqual(len({(t,n) for t,n,_ in pairs}),40)
        self.assertEqual(sum(a for _,_,a in pairs),20)
        self.assertEqual({n for _,n,_ in pairs},set(range(28)))

    def test_commands(self):
        self.assertEqual(reg.measure(40,'<user:calm><emo:happy>好<cmd:sing>')['hit'],1)
        self.assertEqual(reg.measure(40,'好<cmd:sing><cmd:sing>')['hit'],0)
        self.assertEqual(reg.measure(0,'<cmd:photo>')['extra'],1)
        self.assertEqual(reg.measure(28,'<act:spin>')['hit'],1)
        self.assertEqual(reg.measure(0,'<cmd:wrong>')['bad_value'],1)

class Analysis(unittest.TestCase):
    def test_scoring(self):
        import regression_report as report
        self.assertTrue(report.hit(dict(n=82,route=0,completed=1)))
        self.assertFalse(report.hit(dict(n=76,route=0,completed=1)))
        self.assertFalse(report.hit(dict(n=96,error=11,completed=1)))
        self.assertTrue(report.hit(dict(n=108,error=0,completed=1,action=0,slots=[])))
        self.assertFalse(report.hit(dict(n=40,hit=1,completed=0)))

    def test_side_mapping(self):
        import regression_report as report
        data=[[a+1,2-a,3,4,1,1-a,a] for _,_,a in reg.blind()]
        stats=report.ratings(data)
        self.assertEqual(stats['preferences'],[[40,0,0,0],[0,40,0,0],[0,0,40,0],
                                               [0,0,0,40],[20,20,0,0]])
        self.assertEqual([len(x) for x in stats['flags']],[40,0])
        data[3][1]=0
        with self.assertRaises(ValueError):
            report.ratings(data)

    def test_pair_direction(self):
        import regression_report as report
        rows=[dict(n=28,t=1,a=0,completed=1,hit=1),
              dict(n=28,t=1,a=1,completed=1,hit=0)]
        self.assertEqual(report.paired(rows)[0],[0,1,0,0])
        with self.assertRaises(ValueError):
            report.paired(rows[:1])

    def test_archive(self):
        import regression_report as report
        rows,data=report.read()
        self.assertEqual(report.ratings(data)['preferences'][-1],[11,11,18,0])
        self.assertEqual(report.paired(rows)[-1],[29,5,5,9])
        for a in (0,1):
            summary=report.summary([r for r in rows if r['a']==a])
            self.assertEqual(len(summary['tags']),[9,14][a])
            self.assertEqual(summary['tools'][1],[9-2*a,12])
