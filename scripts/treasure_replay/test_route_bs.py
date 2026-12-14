import json
import unittest
import route_bs_input as s


class Design(unittest.TestCase):
    def test_only_material(self):
        self.assertEqual(len(list(s.jobs())),320)
        for t,i,k,q in s.jobs():
            a,b = s.request('A',q),s.request('B',q)
            self.assertEqual(a,s.old.request('B',q))
            self.assertFalse(any(s.mask(q)))
            self.assertEqual(len(json.dumps(a,ensure_ascii=False)),len(json.dumps(b,ensure_ascii=False)))
            for x,y in zip(a['messages'],b['messages']):
                self.assertEqual(x['role'],y['role'])
            del a['messages'][1:-1],b['messages'][1:-1]
            self.assertEqual(a,b)

    def test_distinct(self):
        for i,examples in enumerate((s.old.EXAMPLES,s.REPLACEMENT)):
            text=json.dumps(examples,ensure_ascii=False)
            self.assertEqual(s.mask(text),[255,0] if i==0 else [0,255])
            for m in examples:
                for call in m.get('tool_calls',[]):
                    p=s.Parser()
                    p.feed({'tool_calls':[dict(call,index=0)]},1)
                    row=p.finish('tool_calls')
                    self.assertEqual(row['route'],1 if 'recall' in call['id'] else 2)
                    self.assertEqual(row['length'],1)

    def test_both(self):
        p=s.Parser()
        p.feed({'content':'斑马和孔雀'},1)
        self.assertEqual(p.finish('stop')['words'],[1,1])
        self.assertEqual(s.mask('call_demo_play'),[0,0])

class Metrics(unittest.TestCase):
    def test_cross(self):
        from route_bs_report import cross
        r=cross({1:([1,0],[0,2]),2:([0,4],[8,0]),3:([1,1],[1,0]),4:([0,0],[0,0])})
        self.assertEqual(r['switch'],[1])
        self.assertEqual(r['reverse'],[2])
        self.assertEqual(r['tie'],[4])
        self.assertEqual(r['net'],-1)
        self.assertEqual(r['A']['own'],[1,3])
        self.assertEqual(r['B']['alternate'],[2,3])

    def test_archive(self):
        from route_bs_report import report
        out=report()
        for t in ('1/','2/'):
            self.assertEqual(out[t+'args/hits'],{})
            self.assertEqual(out[t+'speech']['paired']['missing'],[])
            self.assertIn(31,out[t+'words/sensitive']['B']['own'])
            self.assertEqual(out[t+'words/main']['reverse'],[])
        self.assertEqual(out['1/words/main']['switch'],[66])
        self.assertEqual(out['2/words/main']['switch'],[])
