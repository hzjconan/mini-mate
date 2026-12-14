import unittest
import rt4_input as rt


class Design(unittest.TestCase):
    def test_schedule(self):
        jobs=list(rt.jobs())
        self.assertEqual(len(jobs),60)
        self.assertEqual(len({x[2] for x in jobs}),16)
        for t in (1,2):
            cases=[(i,q) for turn,i,q in jobs if t==turn]
            self.assertEqual(len(set(i for i,q in cases)),30)
            self.assertEqual(sum(q==rt.FIXED for i,q in cases),15)
            for (i,q),(j,p) in zip(cases[::2],cases[1::2]):
                self.assertEqual(i//2,j//2)
                self.assertNotEqual(i%2,j%2)
                self.assertEqual(rt.frames(q)[0],rt.sa.SESSION)
                self.assertEqual(rt.frames(q)[1]['item']['content'][0]['text'],q)
        self.assertEqual(rt.frames(rt.FIXED)[1:],rt.sa.frames(1))

    def test_similarity(self):
        hist=[]
        x='一二三四五六七八九十甲乙丙丁戊己'
        self.assertTrue(rt.measure(hist,x+'北京',True)['usable'])
        self.assertFalse(rt.measure(hist,'<user:calm>',True)['usable'])
        self.assertFalse(rt.measure(hist,x,False)['usable'])
        row=rt.measure(hist,x+'广州',True)
        self.assertEqual(row['pairs'][0][1:],[16,0,16])
        self.assertEqual(rt.measure(hist,'<emo:happy>'+x+'，北京！',True)['group'],1)

class Metrics(unittest.TestCase):
    def test_overlap(self):
        from rt4_report import summarize
        pairs=[(1,2,[300,17,0,17]),(1,3,[750,18,8,4]),(2,3,[0,2,0,0])]
        r=summarize(pairs)
        self.assertEqual(r['flagged'],2)
        self.assertEqual(r['prefix_only'],1)
        self.assertEqual(r['suffix'],1)
        self.assertEqual(r['affected'],3)
        self.assertEqual(r['max_neighbours'],2)

    def test_archive(self):
        from rt4_report import report
        d=report()
        self.assertEqual(d['usable'],60)
        self.assertEqual(d['distinct'],54)
        self.assertEqual(sorted(map(len,d['exact_groups'])),[2,3,4])
        self.assertEqual(sum(d[k]['n'] for k in ('pooled/0','pooled/1','cross')),1770)
        self.assertEqual(d['same_variant']['n'],15)
        for arm in (0,1):
            for t in (1,2):
                self.assertEqual(d[f'{t}/{arm}']['n'],105)
