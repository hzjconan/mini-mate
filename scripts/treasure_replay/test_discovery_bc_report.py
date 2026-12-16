import unittest

import discovery_bc_input as d
import discovery_bc_report as report


def fixture():
    rows,events=[],[]
    for i,(r,n,a) in enumerate(d.jobs(),1):
        value=80 if n in d.m.POS else (20 if n in d.m.DAILY else 40)
        row=d.score(n,dict(summary='测试',facts=[],obsolete=[],treasureProbability=value))
        row.update(t=r,id=n,arm=a,ms=i,prompt=10,tokens=1,cached=None)
        rows.append(row)
        events.extend([f'{i} {r} {n} {a} begin', f'{i} done'])
    return rows,events


class DiscoveryReportTests(unittest.TestCase):
    def test_integrity(self):
        rows,events=fixture()
        report.validate(rows,events)
        for bad,log in [(rows[:-1],events),(rows[::-1],events),(rows,events[1:])]:
            self.assertRaises(ValueError,report.validate,bad,log)
        for patch in [dict(arm='A'),dict(raw='text'),dict(score=101),dict(score=False),
                      dict(score=None),dict(ms=-1),dict(cached=1000)]:
            self.assertRaises(ValueError,report.validate,[dict(rows[0],**patch)]+rows[1:],events)

    def test_thresholds(self):
        rows,events=fixture()
        b=report.arm_rows(rows,'B')
        self.assertEqual(report.gates(b,40)['counts'],[56,0,6,12,6])
        self.assertEqual(report.gates(b,41)['counts'],[56,0,0,0,0])
        self.assertEqual(report.ranges(b),[[[21,80]],[[41,80]]])
        self.assertEqual(report.gates(b,40)['flips'],[])

    def test_repeated_miss_invalid_and_flip(self):
        b=report.arm_rows(fixture()[0],'B')
        for x in b:
            if x['id']==1: x.update(valid=0,score=None)
            if x['id']==2 and x['t']==2: x.update(score=39)
        metrics=report.gates(b,40)
        self.assertEqual(metrics['misses'],[[1],[1,2]])
        self.assertEqual(metrics['flips'],[2])
        self.assertEqual(report.ranges(b),[[],[]])
        self.assertEqual(report.stability(b)['n'],59)

    def test_history(self):
        rows=report.historical()
        self.assertEqual(report.gates(rows,40)['counts'],[56,1,6,6,3])
        self.assertEqual(report.gates(rows,40)['misses'],[[],[]])
        self.assertEqual(report.gates(rows,40)['daily'],[[],[48]])

    def test_pairing_and_memory(self):
        rows,events=fixture()
        rows=report.arm_rows(rows,'B')
        stats=report.memory(rows)
        self.assertEqual(stats['n'],120)
        self.assertEqual(stats['summary'],120)
        self.assertEqual(stats['tokens'],120)
        self.assertEqual(stats['prompt'],1200)
        self.assertEqual(report.stability(rows)['max'],0)
        self.assertEqual(report.stability(rows)['same'],60)
