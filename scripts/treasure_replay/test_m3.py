import unittest
import m3_input as m


class Gate(unittest.TestCase):
    def test_pairs(self):
        jobs=list(m.jobs())
        self.assertEqual(len(set(jobs)),240)
        for n in range(60):
            a,b=[m.request(n,k) for k in (0,1)]
            if n<40:
                self.assertEqual(m.encode(n,0),m.old.encode(n,0))
            self.assertEqual(b['messages'][0]['content'],a['messages'][0]['content']+'\n'+m.RULE)
            b['messages'][0]=a['messages'][0]
            schema=b['response_format']['json_schema']['schema']
            self.assertEqual(schema['properties'].pop(m.FIELD),{'type':'boolean'})
            schema['required'].remove(m.FIELD)
            self.assertEqual(a,b)
            self.assertNotEqual(next(k for t,i,k in jobs if i==n+1 and t==1),
                                next(k for t,i,k in jobs if i==n+1 and t==2))

    def test_boolean(self):
        for v in ('true',1,None,[],{}):
            self.assertFalse(m.score(1,1,dict(summary='好',facts=[],obsolete=[],mayContainTreasure=v))['valid'])
        for v in (False,True):
            self.assertEqual(m.score(45,1,dict(summary='好',facts=[],obsolete=[],mayContainTreasure=v))['gate'],int(v))

    def test_subgroups(self):
        self.assertEqual(sorted(i for g in m.GROUPS.values() for i in g),list(range(1,61)))
        self.assertEqual(len(m.POS),28)
        self.assertEqual(len(m.DAILY),20)
        self.assertFalse(m.POS & m.DAILY)

    def test_missing_not_negative(self):
        import m3_report
        rows=[dict(a=1,id=n,ms=1,prompt=10,tokens=5,cached=None,valid=int(n!=1),gate=k) for n,k in
              [(1,None),(33,1),(13,1),(25,1),(20,0)]]
        out=m3_report.summary(rows)
        self.assertEqual(out['misses'],[1])
        self.assertEqual(out['invalid'],[1])
        self.assertEqual(out['daily'],[25])
        self.assertEqual(out['other'],[13])
        self.assertEqual(out['total'],3)

    def test_new_layout(self):
        for u in m.USERS[40:]:
            self.assertTrue(u.startswith('【已知事实】\n\n\n【对话记录】\n#1 用户（语气：unknown）：'))
            self.assertEqual(u.count('用户（语气：unknown）'),u.count(' 助手：'))

    def test_archive(self):
        import m3_report
        out=m3_report.report(m3_report.read())
        self.assertEqual(out['B0']['misses'],[])
        self.assertEqual(out['B0']['daily'],[48])
        self.assertEqual(out['B0']['groups']['blocked'],3)
        self.assertEqual(out['B0']['total'],72)
