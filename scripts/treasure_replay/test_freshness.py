import unittest
import freshness as f


class Scoring(unittest.TestCase):
    def test_overlapping_windows(self):
        r=f.recurrence([1,2,1,1,3])
        self.assertEqual(r['repeat_positions'],[3,4])
        self.assertEqual(r['window_starts'],[1,2,3])
        self.assertEqual(r['distances'],[2,1])
        self.assertEqual(r['unique'],3)

    def test_cycle_not_hidden(self):
        r=f.recurrence([1,2,3]*3+[1])
        self.assertEqual(r['windows'],8)
        self.assertEqual(r['window_starts'],[])
        self.assertEqual(r['distances'],[3]*7)
        self.assertEqual(r['unique'],3)

    def test_strip(self):
        a='<user:calm><emo:happy>甲乙，<act:nod>丙丁！'
        self.assertEqual(f.clean(a),f.clean('甲乙丙丁'))
        self.assertEqual(f.clean('<emo:happy>'),'')

    def test_similarity(self):
        scores=f.compare('冰箱里的鸡蛋笑裂了',['冰箱里的鸡蛋笑裂了','太阳很大','一直笑裂了'])
        self.assertEqual(scores[0],[1000,9,9])
        self.assertEqual(scores[1],[0,0,0])
        self.assertEqual(scores[2][1:],[3,3])

    def test_no_blank_credit(self):
        self.assertEqual(f.recurrence([])['windows'],0)
        with self.assertRaises(ValueError):
            f.recurrence([1,0,2])


class Input(unittest.TestCase):
    def test_prompt_and_budget(self):
        import freshness_input as sa
        self.assertEqual(len(list(sa.jobs())),60)
        hist=sa.start()
        req=sa.request(hist,1)
        self.assertEqual(req['messages'][-1]['content'],'给我讲个笑话')
        self.assertNotIn('tools',req)
        hist=req['messages']+[dict(role='assistant',content='测试回复')]
        req=sa.request(hist,2)
        self.assertEqual(req['messages'][-1]['content'],'再来一个')
        self.assertEqual(req['messages'][2]['content'],'测试回复')
        self.assertEqual(len(sa.start()),1)
        self.assertNotIn('测试回复',str(sa.start()))
        self.assertRaises(ValueError,sa.request,hist,5)


class Report(unittest.TestCase):
    def test_flags(self):
        from freshness_report import flag
        self.assertTrue(flag([500,1,0]))
        self.assertTrue(flag([0,16,0]))
        self.assertTrue(flag([0,8,8]))
        self.assertFalse(flag([499,15,7]))

    def test_archive(self):
        import freshness_report as sa
        d=sa.report()
        self.assertEqual(d['timing']['n_first'],60)
        self.assertEqual(len(d['sessions']),6)
        self.assertEqual(sum(d['pair_counts'].values()),1770)
        self.assertEqual(d['exact_totals']['adjacent'],4)
        self.assertEqual(d['exact_totals']['repeated_windows'],6)
        self.assertEqual(d['pooled_unique'],55)
        self.assertEqual(d['human'],'pending')
