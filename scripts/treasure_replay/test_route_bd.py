import unittest
import route_bd_input as d


class Design(unittest.TestCase):
    def test_cross(self):
        cs = d.cases()
        old = {v[0] for v in d.previous.cases().values()}
        main = [cs[i][0] for i in range(301,349)]
        self.assertEqual(len(set(main)),48)
        self.assertFalse(old.intersection(main))
        for n,topic in enumerate(d.PLAN['topics']):
            for j in range(6):
                i=301+j*8+n*2
                self.assertIn(topic,cs[i][0])
                self.assertEqual(cs[i][0].replace('笑话','故事'),cs[i+1][0])
        self.assertEqual(len(cs),80)
        for q,_,_ in cs.values():
            self.assertEqual(d.mask(q),0)

    def test_fixed(self):
        jobs=list(d.jobs())
        self.assertEqual(len(jobs),320)
        first={}
        for (t,i,k,q),(u,j,l,s) in zip(jobs[::2],jobs[1::2]):
            self.assertEqual((t,i,q),(u,j,s))
            self.assertNotEqual(k,l)
            if t==1:
                first[i]=k
            else:
                self.assertNotEqual(first[i],k)
            a,b=d.request('A',q),d.request('B',q)
            self.assertEqual(a,d.previous.request('B',q))
            self.assertEqual(b['messages'][5:9],d.EXTRA)
            del b['messages'][5:9]
            sys=b['messages'][0]
            sys['content']=sys['content'].replace('以下三组对话','以下两组对话')
            self.assertEqual(a,b)
        self.assertEqual(list(first.values()).count('A'),40)

    def test_example(self):
        p=d.Parser()
        call=d.EXTRA[1]['tool_calls'][0]
        self.assertEqual(call['id'],d.EXTRA[2]['tool_call_id'])
        p.feed({'tool_calls':[dict(call,index=0)]},10)
        self.assertEqual(p.finish('tool_calls')['kind'],0)
        p=d.Parser()
        p.feed({'content':'树懒'},1)
        self.assertEqual(p.finish('stop')['extra_text'],1)

class Metrics(unittest.TestCase):
    def test_joint(self):
        from route_bd_report import split
        r=split([301,303],[302,306])
        self.assertEqual(r['joint'],[301])
        self.assertEqual(r['joke_only'],[303])
        self.assertEqual(r['story_only'],[305])
        self.assertEqual(len(r['neither']),21)

    def test_archive(self):
        from route_bd_report import report
        out=report()
        for t in ('1/','2/'):
            for k in 'AB':
                arm=out[t+k]
                self.assertEqual(arm['timing']['n'],80)
                self.assertEqual(arm['template'][1],[4,4,4])
                self.assertEqual(arm['template'][2],[0,0,0])
                self.assertEqual(sum(v[2] for v in arm['topic']),len(arm['joint']))
                self.assertEqual(out[t+'negative']['missing'],[])
        self.assertEqual(out['joint/loss']['repeated'],[307])
