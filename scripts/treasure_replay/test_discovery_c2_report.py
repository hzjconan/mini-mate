import unittest
import discovery_c2_input as d
import discovery_c2_report as rep


def fixture():
    rows,events=[],[]
    for i,(r,n,arm) in enumerate(d.jobs(),1):
        score=80 if n in d.m.POS else 0
        if (r,n,arm)==(1,1,'C2') or (r,n,arm)==(2,2,'C'):
            score=10
        if n==19 and arm=='C2':
            score=100
        row=d.score(n,dict(summary='测试',facts=[],obsolete=[],treasureProbability=score))
        row.update(t=r,id=n,arm=arm,ms=i,prompt=12,tokens=1,cached=None)
        rows.append(row)
        events.extend([f'{i} {r} {n} {arm} begin',f'{i} done'])
    return rows,events


class C2ReportTests(unittest.TestCase):
    def test_wrong_arm_cannot_pass_for_control(self):
        rows,events=fixture()
        rep.validate(rows,events)
        for patch in (dict(arm='B'),dict(raw='unwanted'),dict(score=101)):
            self.assertRaises(ValueError,rep.validate,[dict(rows[0],**patch)]+rows[1:],events)
        self.assertRaises(ValueError,rep.validate,rows,events[:-1])
        self.assertRaises(ValueError,rep.validate,rows,events[::-1])
        self.assertRaises(ValueError,rep.validate,rows[:-1],events)

    def test_pairs(self):
        rows,_=fixture()
        diffs=rep.differences(rows,40)
        self.assertEqual(diffs['complete'],{'C':[(1,1)],'C2':[(2,2)]})
        self.assertEqual(diffs['blocked'],{'C':[],'C2':[(1,19),(2,19)]})
        self.assertEqual(rep.differences(rows,10)['complete'],{'C':[],'C2':[]})

    def test_report(self):
        rows,events=fixture()
        rep.validate(rows,events)
        text=rep.render(rows)
        self.assertIn('C2 gate40',text)
        self.assertIn('C2 thresholds',text)
        self.assertIn('C2 memory2',text)
        self.assertNotIn('测试',text)
