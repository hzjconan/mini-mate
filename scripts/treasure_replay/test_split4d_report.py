import unittest
import split4d as s
from test_split4d import obj
import split4d_report as rep


def fixture():
    rows,events=[],[]
    def emit(r,n,k,reply,ids=()):
        i=len(rows)+1
        x=s.grade(r,n,k,reply,ids)
        x.update(i=i,r=r,n=n,stage=k,ms=200 if k=='X' else 100,tin=15,tout=9)
        rows.append(x)
        events.extend([f'{i} {r} {n} {k} begin', f'{i} done'])

    for r,n in s.pairs():
        for k in s.order(r,n):
            if n==1:
                emit(r,n,k,obj(n,k,(1,2),r))
                if k=='M':
                    emit(r,n,'X',obj(n,'X',r=r),(1,2))
            else:
                name='share' if k=='J' else 'discovery'
                emit(r,n,k,dict(summary='例',facts=[],obsolete=[],**{name:None}))
    return rows,events


class ReplayTests(unittest.TestCase):
    def test_cost_and_denominators(self):
        rows,log=fixture()
        groups=rep.validate(rows,log)
        self.assertEqual(len(groups),32)
        self.assertEqual(rep.timing(groups[1,1],'S','ms'),300)
        self.assertEqual(rep.timing(groups[1,2],'S','ms'),100)
        self.assertEqual(rep.summary(groups,1,'S')['content'],1)
        self.assertEqual(rep.summary(groups,1,'S')['negative'],5)
        self.assertEqual(rep.summary(groups,1,'S')['missed_gate'],10)
        self.assertIn('64',rep.render(rows,log))

    def test_integrity(self):
        rows,events=fixture()
        for bad,log in [(rows[:-1],events),(rows[1:],events[2:]),(rows,events[::-1])]:
            self.assertRaises(ValueError,rep.validate,bad,log)
        for field,val in [('ms',-1),('raw','private'),('stage','X'),('send',[9]),('accepted',3)]:
            self.assertRaises(ValueError,rep.validate,[dict(rows[0],**{field:val})]+rows[1:],events)

    def test_extra_call_needs_gate(self):
        rows,events=fixture()
        next(x for x in rows if x['stage']=='M' and x['n']==1).update(send=[],why='empty',policy=0)
        self.assertRaises(ValueError,rep.validate,rows,events)

    def test_missing_usage_never_estimated(self):
        rows,events=fixture()
        next(x for x in rows if x['stage']=='X' and x['r']==1)['tin']=-1
        self.assertEqual(rep.timing(rep.validate(rows,events)[1,1],'S','tin'),-1)
