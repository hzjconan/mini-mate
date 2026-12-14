import unittest
import route_a_input as base
import route_a2_input as trial


class Trial(unittest.TestCase):
    def test_fixed(self):
        self.assertEqual(list(base.jobs()),list(trial.jobs()))
        for _,_,arm,q in trial.jobs():
            obj = trial.request(arm,q)
            self.assertEqual(obj.pop('model'),'qwen3.8-flash')
            self.assertIs(obj.pop('enable_thinking'),False)
            original = base.request(arm,q)
            del original['model'], original['thinking']
            self.assertEqual(obj,original)

    def test_diagnostics(self):
        for text,prefix,route in [('<P>多余内容',2,-1),('<R>{}',1,-1),
                                  ('<S>好呀',3,3),('未标记',-1,-1)]:
            p = trial.Parser()
            p.feed(text,10)
            r = p.finish()
            self.assertEqual((r['marker'],r['route']),(prefix,route))

    def test_archive(self):
        from route_a2_report import report
        out = report()
        for t in (1,2):
            self.assertEqual(out[t]['recall_markers'],{1:12})
            self.assertEqual(len(out[t]['recall_invalid']),9)
            self.assertEqual(len(out[t]['play']),8)
            self.assertEqual(out[t]['spoof'][1]['route'],2)
            self.assertEqual(out[t]['missing_calls'],[])
