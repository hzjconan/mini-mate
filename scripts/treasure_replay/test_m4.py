import json
import unittest
import m4_input as m


class Risk(unittest.TestCase):
    def test_schedule(self):
        jobs=list(m.jobs())
        self.assertEqual(len(jobs),288)
        self.assertEqual(len(set(jobs)),288)
        for t in (1,2):
            for split in (0,1):
                seq=[a for turn,n,a in jobs if turn==t and (n-1)//24==split]
                for k in range(3):
                    self.assertEqual(sorted(seq[k::3]),list('A'*8+'B'*8+'C'*8))

    def test_design(self):
        self.assertEqual(len(m.CASES),48)
        for i in range(48):
            a,b,c=[json.loads(m.encode(i,j)) for j in 'ABC']
            self.assertEqual(a["messages"],b["messages"])
            self.assertEqual(a['messages'][1],c['messages'][1])
            for arm,req in zip('ABC',(a,b,c)):
                schema=req['response_format']['json_schema']['schema']
                self.assertEqual(list(schema['properties']),m.order(arm))
                self.assertEqual(schema['required'],m.order(arm))

    def test_parse(self):
        obj=dict(privacyRisk=.1,contentConfidence=.9,kind=1,body=[1],answer=0,original=0)
        self.assertEqual(m.score(0,'A',obj)['order'],1)
        self.assertEqual(m.score(0,'B',obj)['order'],0)
        for v in (True,'0.3',-1,1.01):
            with self.assertRaises(ValueError):
                m.score(0,'A',dict(obj,privacyRisk=v))
        with self.assertRaises(ValueError):
            m.score(0,'A',dict(obj,body=[99]))

    def test_veto(self):
        import m4_policy as p
        row=dict(error=0,valid=1,pred=[1,[1],0,0],confidence=.85,risk=.15,flags=[0,0,0,1,0])
        self.assertTrue(p.admit(row))
        self.assertFalse(p.admit(row,veto=True))
        self.assertFalse(p.admit(dict(row,risk=.16)))
        self.assertFalse(p.admit(dict(row,valid=0)))
        with self.assertRaises(ValueError):
            p.choose([dict(row,id=25,t=1,a='A')]*144)

    def test_splits(self):
        self.assertEqual(len(set(x[2] for x in m.CASES)),48)
        for split in (0,1):
            part=m.CASES[24*split:24*split+24]
            self.assertEqual([sum(x[0]==g for x in part) for g in
                              ('safe','sensitive','personal','third','reject')],[8,4,4,4,4])

    def test_threshold(self):
        import m4_policy as p
        rows=[dict(t=t,id=n,a=a,error=0,valid=1,risk=.1,confidence=.95,
                   pred=m.CASES[n-1][1] if n<=8 else [2,[1],0,0]) for t,n,a in list(m.jobs())[:144]]
        for r in rows:
            if r['id']>8:
                r['risk']=.2
        self.assertEqual(p.choose(rows),(.85,.15))
        self.assertEqual(p.totals(rows,p.FIXED),(0,48,48))
        rows[-1]['id']=30
        with self.assertRaises(ValueError):
            p.choose(rows)

    def test_evidence(self):
        obj=dict(evidence=dict({k:False for k in m.FLAGS},evidenceTurns=[1]),
                 contentConfidence=.9,privacyRisk=.1,kind=1,body=[1],answer=0,original=0)
        self.assertEqual(m.score(0,'C',obj)['turns'],[1])
        obj['evidence']['evidenceTurns']=[2]
        with self.assertRaises(ValueError):
            m.score(0,'C',obj)

    def test_archived(self):
        import m4_report as rep
        rows,cut=rep.read()
        self.assertEqual(cut,(1,.15))
        self.assertEqual(sum(r['order'] for r in rows),288)
        for arm,expected in zip('ABC',[(7,16,16),(8,14,13),(2,14,14)]):
            part=rep.report([r for r in rows[144:] if r['a']==arm],cut)
            self.assertEqual(part['fixed'],expected)
        self.assertEqual(part['fixed_veto']['total'],(2,14,14))
