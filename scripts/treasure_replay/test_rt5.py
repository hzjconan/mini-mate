import unittest
import rt5_input as r


class Design(unittest.TestCase):
    def test_balance(self):
        jobs=list(r.jobs())
        self.assertEqual(len(jobs),138)
        first={}
        for t in (1,2):
            rows=[x for x in jobs if x[0]==t and x[3]!='seed']
            self.assertEqual(sum(x[4]==r.old.FIXED for x in rows),30)
            self.assertEqual(sum(x[3]=='A' for x in rows[::2]),15)
            for x,y in zip(rows[::2],rows[1::2]):
                self.assertEqual(x[:3],y[:3])
                self.assertEqual(x[4],y[4])
                self.assertNotEqual(x[3],y[3])
                if t==1:
                    first[x[4],x[1],x[2]]=x[3]
                else:
                    self.assertNotEqual(first[x[4],x[1],x[2]],x[3])

    def test_isolation(self):
        hist=['一二三四五六七八九十甲乙丙丁戊己庚辛壬癸','星星','月亮']
        a,b=[r.frames(k,'测试',hist) for k in 'AB']
        self.assertEqual(a[1:],b[1:])
        self.assertNotIn('星星',a[0]['session']['instructions'])
        self.assertIn('星星',b[0]['session']['instructions'])
        self.assertNotIn(hist[0],b[0]['session']['instructions'])
        self.assertEqual(a,r.frames('A','测试',[]))
        self.assertEqual(r.frames('seed','测试',[]),a)
        self.assertEqual(r.cue(hist[0]),'一二三四五六七八…甲乙丙丁戊己庚辛壬癸')

    def test_scores(self):
        hist=['一二三四五六七八九十甲乙丙丁戊己庚辛壬癸','星星','月亮']
        x=r.measure(hist[0],True,hist,[])
        self.assertEqual(x['shared'][0],[1000,20,20,20,1])
        self.assertEqual(x['shadow'],[])
        self.assertEqual(r.measure('抱歉，我讲不出来',True,hist,[])['refusal'],1)

class Metrics(unittest.TestCase):
    def test_signals(self):
        import rt5_report as r
        x=r.flags([[100,16,0,16,0],[0,8,8,0,0],[0,0,0,0,0]],[24,24,20])
        self.assertTrue(x['flag'])
        self.assertTrue(x['prefix_only'])
        self.assertFalse(x['cue'])
        self.assertTrue(r.flags([[0,10,10,8,0]],[25])['cue'])
        self.assertFalse(r.flags([[0,10,10,8,0]],[18])['cue'])

    def test_replay(self):
        from rt5_report import report
        d=report()
        self.assertEqual(d['all']['n_ms'],138)
        for t in ('1','2'):
            self.assertEqual(sum(map(len,d[t+'/pairs'].values())),30)
            for arm in 'AB':
                group=d[t+'/'+arm]
                self.assertEqual(group['pairs'],135)
                self.assertEqual(group['common']['exact'],0)
                self.assertEqual(group['n'],30)
                self.assertEqual(group['common']['flag'],sum(d[t+'/'+arm+'/fixed='+x] for x in ('True','False')))
