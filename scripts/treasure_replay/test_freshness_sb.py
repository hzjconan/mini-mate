import unittest
import freshness_sb_input as s


class Design(unittest.TestCase):
    def test_balance(self):
        jobs=list(s.jobs())
        self.assertEqual(len(jobs),120)
        order={}
        for (t,i,k,q),(u,j,l,p) in zip(jobs[::2],jobs[1::2]):
            self.assertEqual((t,i,q),(u,j,p))
            self.assertEqual({k,l},{'A','B'})
            if t==1:
                order[i]=k
            else:
                self.assertNotEqual(order[i],k)
        self.assertEqual(list(order.values()).count('A'),15)
        for k in 'AB':
            self.assertEqual([(t,i,q) for t,i,a,q in jobs if a==k],list(s.old.jobs()))

    def test_prompt_only(self):
        import rt5_input as prior
        for t,i,k,q in s.jobs():
            a=s.frames('A',q)
            b=s.frames('B',q)
            self.assertEqual(a,s.old.frames(q))
            self.assertEqual(b,prior.frames('A',q,[]))
            self.assertEqual(b[0]['session']['instructions'],a[0]['session']['instructions']+'\n\n'+prior.RULE)
            self.assertEqual(a[1:],b[1:])

    def test_flags(self):
        hist=[]
        self.assertTrue(s.measure(hist,'<emo:happy>抱歉，我想不出来',True)['refusal'])
        self.assertFalse(s.measure(hist,'<user:calm>',True)['usable'])
        self.assertTrue(s.measure(hist,'最近讲过了',True)['mention'])

class Metrics(unittest.TestCase):
    def test_counts(self):
        import freshness_sb_report as s
        h=[]
        rows=[]
        for i,text in enumerate(['abcdefghij1234567890','abcdefghij1234567890','短句','另一条','不一样']):
            row=s.trial.measure(h,text,True)
            row.update(turn=1,case=2*i,raw=3,first=4,sentence=5,ms=6,prompt=3,tokens=5,ack=3)
            rows.append(row)
        result=s.summary(rows)
        self.assertEqual(result['pairs']['n'],10)
        self.assertEqual(result['unique'],4)
        self.assertEqual(result['exact_pairs'],1)
        self.assertEqual(result['recent'],[2])
        self.assertEqual(result['coverage70'],1)

    def test_archive(self):
        from freshness_sb_report import report
        out=report()
        for k in 'AB':
            self.assertEqual(out[k]['usable'],60)
            self.assertEqual(out[k]['pairs']['n'],1770)
            for t in ('1','2'):
                prefix=f'{t}/{k}/'
                total=out[prefix+'all']['pairs']
                self.assertEqual(total['n'],435)
                self.assertEqual(total['flagged'],sum(out[prefix+m]['pairs']['flagged']
                                                      for m in ('fixed','varied','cross')))
