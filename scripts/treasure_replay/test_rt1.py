import unittest
from collections import Counter
import rt1_input as rt


class Design(unittest.TestCase):
    def test_inputs(self):
        self.assertEqual(len(rt.CASES),64)
        self.assertEqual(len(set(c['q'] for c in rt.CASES)),64)
        self.assertFalse(any(name in c['q'] for name in ('recall_memory','play_content') for c in rt.CASES))
        self.assertEqual(Counter(c['expected'] for c in rt.CASES),{0:40,1:12,2:12})
        jobs=list(rt.jobs())
        self.assertEqual(len(jobs),160)
        for t in (1,2):
            self.assertEqual(sum(arm=='base' for turn,arm,c in jobs if t==turn),16)
        for c in rt.CASES[:16]:
            arms=[k for t,k,v in jobs if c==v]
            self.assertEqual(arms[:2],arms[2:][::-1])
            self.assertEqual(set(arms),{'base','auto'})

    def test_scores(self):
        call=dict(name='play_content',call_id='a',arguments='{"type":"story"}')
        self.assertEqual(rt.score([call],False,1,True)['route'],2)
        self.assertEqual(rt.score([call],False,0,True)['route'],-1)
        self.assertEqual(rt.score([call],True,1,True)['route'],-1)
        self.assertEqual(rt.score([],True,0,True)['route'],0)
        self.assertEqual(rt.score([],False,0,True)['route'],-1)

class Metrics(unittest.TestCase):
    def test_play(self):
        from rt1_report import summary
        c={61:dict(expected=2,kind=0),62:dict(expected=2,kind=1),63:dict(expected=2,kind=3)}
        rows=[dict(id=i,route=v,name=v,kind=k,tool=None if v==0 else 50,length=0,
                   mixed=0,internal=0,error=0,ms=200,first=100 if v==0 else None,
                   sentence=None,args_done=None,tokens=20,prompt=10,ack=10)
              for i,v,k in [(61,0,-1),(62,2,1),(63,2,1)]]
        d=summary(rows,c)
        self.assertEqual(d['direct'],[61])
        self.assertEqual(d['strict'],[62])
        self.assertEqual(d['mismatch'],[63])

    def test_archive(self):
        from rt1_report import report
        d=report()
        self.assertEqual(d['all']['n'],160)
        self.assertEqual(d['all']['tool_n'],19)
        for t in ('1/','2/'):
            self.assertEqual(d[t+'negative']['attempt'],[])
            self.assertEqual(d[t+'play']['attempt'],[])
            self.assertEqual(len(d[t+'compare_paired']['ids']),16)
