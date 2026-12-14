import unittest
import route_a2_input as old
import route_a3_input as trial


class Trial(unittest.TestCase):
    def test_fixed(self):
        self.assertEqual(list(old.jobs()),list(trial.jobs()))
        for _,_,arm,q in trial.jobs():
            self.assertEqual(trial.request(arm,q),dict(old.request(arm,q),model='qwen4-35b-a3b'))

    def test_errors(self):
        valid = '<R>{"focus":"蜗牛","alias":"小蜗","phrase":"蜗牛赛跑"}'
        for code,text in enumerate([valid,'没有标记','<D>','<S>Hi','<P>多余内容',
                                    '<R>','<R>不是对象','<R>{', valid+'结束',
                                    '<R>{"focus":"重复","focus":"键"}','<R>{"focus":"蜗牛"}',
                                    valid.replace('蜗牛赛跑',''),'<R><P>']):
            p = trial.Parser()
            for ch in text:
                p.feed(ch,5)
            r = p.finish()
            self.assertEqual(r['error'],code,text)
            self.assertEqual(r['route']==-1,code>0)

    def test_archive(self):
        from route_a3_report import report
        out = report()
        for t in (1,2):
            self.assertEqual(out[t]['recall_markers'][1],11)
            self.assertFalse(out[t]['recall'] or out[t]['play'])
            self.assertEqual(out[t]['spoof'][1]['route'],2)
            self.assertEqual(out[t]['missing_calls'],[])
            self.assertEqual(sorted(i for ids in out[t]['errors'].values() for i in ids),
                             out[t]['invalid'])
