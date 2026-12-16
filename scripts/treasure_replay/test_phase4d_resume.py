import unittest
import phase4d as p


class Resume(unittest.TestCase):
    def test_all_case_metadata(self):
        for r,n,a in p.jobs():
            row,_ = p.score(r,n,a,dict(summary='例', facts=[], obsolete=[], share=None))
            self.assertEqual(row['ok'], int(n>11))
            self.assertEqual(row['fiction'],0 if n==10 else -1)
            self.assertEqual(row['fact'],0 if n in (10,15) else -1)
